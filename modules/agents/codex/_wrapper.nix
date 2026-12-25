{
  baseSettings,
  nixProjectSettings,
  configDir,
  codexPkg,
  codexBashWrapper,
  homeDir,
  scratchDir,
  lib,
  pkgs,
  extraEnv ? { },
}:
let
  codexEnv = import ./_env.nix;
  envExports = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (name: value: "export ${name}=${lib.escapeShellArg value}") (
      codexEnv.vars // extraEnv
    )
  );

  tomlFormat = pkgs.formats.toml { };
  coreutilsId = lib.getExe' pkgs.coreutils "id";
  coreutilsMktemp = lib.getExe' pkgs.coreutils "mktemp";
  coreutilsMv = lib.getExe' pkgs.coreutils "mv";
  coreutilsRm = lib.getExe' pkgs.coreutils "rm";
  coreutilsSha256sum = lib.getExe' pkgs.coreutils "sha256sum";
  findutilsFind = lib.getExe' pkgs.findutils "find";
  nssWrapperLib = "${pkgs.nss_wrapper}/lib/libnss_wrapper.so";

  baseConfigFile = tomlFormat.generate "codex-config-base" baseSettings;
  nixProjectsFile = tomlFormat.generate "codex-nix-projects" nixProjectSettings;

  tomlMergePython = pkgs.python3.withPackages (ps: [ ps.tomlkit ]);
  tomlMergeScript = pkgs.writeText "codex-merge-config.py" ''
    from pathlib import Path
    import sys
    import tomllib
    import tomlkit


    def load_toml(label: str, path_str: str) -> dict:
        path = Path(path_str)
        if not path.exists():
            return {}
        try:
            raw = path.read_text(encoding="utf-8")
        except OSError as exc:
            raise SystemExit(f"{label}: failed to read {path}: {exc}") from exc
        if not raw.strip():
            return {}
        try:
            return tomllib.loads(raw)
        except tomllib.TOMLDecodeError as exc:
            raise SystemExit(f"{label}: invalid TOML in {path}: {exc}") from exc


    def deep_merge(base: dict, override: dict) -> dict:
        for key, value in override.items():
            current = base.get(key)
            if isinstance(current, dict) and isinstance(value, dict):
                deep_merge(current, value)
            else:
                base[key] = value
        return base


    base_path, nix_projects_path, user_projects_path, overrides_path, out_path = sys.argv[1:6]
    merged = {}
    for label, path in (
        ("base config", base_path),
        ("nix-managed projects", nix_projects_path),
        ("user-managed projects", user_projects_path),
        ("user overrides", overrides_path),
    ):
        deep_merge(merged, load_toml(label, path))

    out_file = Path(out_path)
    try:
        out_file.write_text(tomlkit.dumps(merged), encoding="utf-8")
    except OSError as exc:
        raise SystemExit(f"failed to write merged config to {out_file}: {exc}") from exc
  '';

  # Wrapper that assembles config.toml before launching codex.
  # Uses parser-based TOML merge with precedence:
  # base settings < nix-managed projects < user-managed projects < user overrides.
  # Execpolicy is not merged here; Codex loads rules separately from CODEX_HOME/rules/.
  # Re-merges only when the input file hashes change.
  codexWrapped = pkgs.writeShellScriptBin "codex" ''
    ${envExports}
    cfgDir="''${CODEX_HOME:-${configDir}}"
    export CODEX_HOME="$cfgDir"
    base="$cfgDir/config.base.toml"
    nixProjects="$cfgDir/projects.nix.toml"
    userProjects="$cfgDir/trusted-projects.toml"
    userOverrides="$cfgDir/overrides.toml"
    out="$cfgDir/config.toml"
    mergeStamp="$cfgDir/config.merge.sha256"
    nssDir="$cfgDir/runtime/nss"
    passwdFile="$nssDir/passwd"
    groupFile="$nssDir/group"
    tmpDir=${lib.escapeShellArg scratchDir}
    tmpOut=""
    tmpStamp=""
    tmpPasswd=""
    tmpGroup=""

    mkdir -p "$cfgDir"
    mkdir -p "$tmpDir" || {
      echo "codex-wrapper: ERROR: failed to create scratch directory at $tmpDir" >&2
      exit 1
    }
    export TMPDIR="$tmpDir"

    # Temp files a SIGKILLed launch left behind; the age bound spares a concurrent launch's.
    for staleDir in "$cfgDir" "$nssDir"; do
      [ -d "$staleDir" ] || continue
      ${findutilsFind} "$staleDir" -maxdepth 1 -type f \
        \( -name 'codex-config.????????.toml' -o -name 'codex-config-stamp.????????' \
          -o -name 'passwd.????????' -o -name 'group.????????' \) \
        -mmin +1 -delete \
        || echo "codex-wrapper: WARNING: failed to remove stale temp files in $staleDir" >&2
    done

    cleanupMergeArtifacts() {
      if [ -n "$tmpOut" ] && [ -e "$tmpOut" ]; then
        ${coreutilsRm} -f -- "$tmpOut"
      fi
      if [ -n "$tmpStamp" ] && [ -e "$tmpStamp" ]; then
        ${coreutilsRm} -f -- "$tmpStamp"
      fi
    }

    cleanupNssArtifacts() {
      if [ -n "$tmpPasswd" ] && [ -e "$tmpPasswd" ]; then
        ${coreutilsRm} -f -- "$tmpPasswd"
      fi
      if [ -n "$tmpGroup" ] && [ -e "$tmpGroup" ]; then
        ${coreutilsRm} -f -- "$tmpGroup"
      fi
    }

    hashInputs() {
      for path in "$base" "$nixProjects" "$userProjects" "$userOverrides"; do
        if [ -f "$path" ]; then
          printf 'file\t%s\t' "$path"
          ${coreutilsSha256sum} "$path"
        else
          printf 'missing\t%s\n' "$path"
        fi
      done | ${coreutilsSha256sum} | awk '{print $1}'
    }

    prepareBashShellOverride() {
      uid="$(${coreutilsId} -u)" || {
        echo "codex-wrapper: ERROR: failed to resolve current uid" >&2
        exit 1
      }
      gid="$(${coreutilsId} -g)" || {
        echo "codex-wrapper: ERROR: failed to resolve current gid" >&2
        exit 1
      }
      user="$(${coreutilsId} -un 2>/dev/null)" || user="user"
      group="$(${coreutilsId} -gn 2>/dev/null)" || group="group"

      mkdir -p "$nssDir" || {
        echo "codex-wrapper: ERROR: failed to create NSS runtime dir at $nssDir" >&2
        exit 1
      }
      tmpPasswd="$(${coreutilsMktemp} "$nssDir/passwd.XXXXXXXX")" || {
        echo "codex-wrapper: ERROR: failed to create temp NSS passwd file in $nssDir" >&2
        exit 1
      }
      trap cleanupNssArtifacts EXIT INT TERM
      tmpGroup="$(${coreutilsMktemp} "$nssDir/group.XXXXXXXX")" || {
        echo "codex-wrapper: ERROR: failed to create temp NSS group file in $nssDir" >&2
        exit 1
      }
      printf '%s:x:%s:%s::%s:%s\n' \
        "$user" \
        "$uid" \
        "$gid" \
        "''${HOME:-${homeDir}}" \
        "${codexBashWrapper}/bin/bash" > "$tmpPasswd" || {
          echo "codex-wrapper: ERROR: failed to write NSS passwd override at $tmpPasswd" >&2
          exit 1
        }
      printf '%s:x:%s:\n' "$group" "$gid" > "$tmpGroup" || {
        echo "codex-wrapper: ERROR: failed to write NSS group override at $tmpGroup" >&2
        exit 1
      }
      ${coreutilsMv} -f -- "$tmpGroup" "$groupFile" || {
        echo "codex-wrapper: ERROR: failed to install NSS group override at $groupFile" >&2
        exit 1
      }
      tmpGroup=""
      ${coreutilsMv} -f -- "$tmpPasswd" "$passwdFile" || {
        echo "codex-wrapper: ERROR: failed to install NSS passwd override at $passwdFile" >&2
        exit 1
      }
      tmpPasswd=""
      trap - EXIT INT TERM

      export CODEX_ORIGINAL_LD_PRELOAD="''${LD_PRELOAD-}"
      export LD_PRELOAD="${nssWrapperLib}''${LD_PRELOAD:+:$LD_PRELOAD}"
      export NSS_WRAPPER_PASSWD="$passwdFile"
      export NSS_WRAPPER_GROUP="$groupFile"
    }

    if [ -f "$base" ]; then
      inputHash="$(hashInputs)"
      cachedHash=""
      if [ -f "$mergeStamp" ]; then
        read -r cachedHash < "$mergeStamp" || cachedHash=""
      fi

      if [ ! -s "$out" ] || [ "$cachedHash" != "$inputHash" ]; then
        tmpOut="$(${coreutilsMktemp} "$cfgDir/codex-config.XXXXXXXX.toml")" || {
          echo "codex-wrapper: ERROR: failed to create temporary config file in $cfgDir" >&2
          exit 1
        }
        trap cleanupMergeArtifacts EXIT INT TERM
        tmpStamp="$(${coreutilsMktemp} "$cfgDir/codex-config-stamp.XXXXXXXX")" || {
          echo "codex-wrapper: ERROR: failed to create temporary stamp file in $cfgDir" >&2
          exit 1
        }

        if ${tomlMergePython}/bin/python ${tomlMergeScript} "$base" "$nixProjects" "$userProjects" "$userOverrides" "$tmpOut"; then
          if [ -s "$tmpOut" ]; then
            if ! printf '%s\n' "$inputHash" > "$tmpStamp"; then
              echo "codex-wrapper: ERROR: failed to write merge stamp to $tmpStamp" >&2
              exit 1
            fi
            ${coreutilsMv} -f -- "$tmpOut" "$out" || {
              echo "codex-wrapper: ERROR: failed to install merged config at $out" >&2
              exit 1
            }
            tmpOut=""
            ${coreutilsMv} -f -- "$tmpStamp" "$mergeStamp" || {
              echo "codex-wrapper: ERROR: failed to install merge stamp at $mergeStamp" >&2
              exit 1
            }
            tmpStamp=""
            trap - EXIT INT TERM
          else
            echo "codex-wrapper: ERROR: merged config is empty or missing at $tmpOut" >&2
            exit 1
          fi
        else
          mergeStatus=$?
          echo "codex-wrapper: ERROR: failed to merge config (exit $mergeStatus)" >&2
          echo "codex-wrapper: ERROR: base=$base nixProjects=$nixProjects userProjects=$userProjects userOverrides=$userOverrides out=$out" >&2
          exit "$mergeStatus"
        fi
      fi
    fi

    prepareBashShellOverride
    # Desktop appends its rollout flag after app-server. Let the merged
    # configuration choose the same credential backend as the CLI.
    if [[ "''${CODEX_INTERNAL_ORIGINATOR_OVERRIDE-}" == "Codex Desktop" &&
          ( "$1" == app-server || ( "$1" == -c && "$2" == features.code_mode_host=true && "$3" == app-server ) ) ]]; then
      args=()
      while (( $# )); do
        [[ "$1" == -- ]] && break
        if [[ ( "$1" == -c || "$1" == --config ) && "$2" == features.secret_auth_storage=true ]]; then
          shift 2
          continue
        fi
        args+=("$1")
        shift
      done
      set -- "''${args[@]}" "$@"
    fi
    exec ${lib.getExe codexPkg} --no-daemon "$@"
  '';
in
{
  inherit
    baseConfigFile
    codexWrapped
    nixProjectsFile
    ;
}
