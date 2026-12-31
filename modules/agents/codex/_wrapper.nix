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
  mergeLib = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./codex_merge.py
      ./codex_trust.py
    ];
  };
  tomlMergeScript = pkgs.writeText "codex-merge-config.py" ''
    from pathlib import Path
    import sys
    import tomlkit

    sys.path.insert(0, "${mergeLib}")
    from codex_merge import merged_config
    from codex_trust import record_trust, save_trust

    base = Path(sys.argv[1])
    merged = merged_config(base, base.parent)
    if sys.argv[2:] == ["--save-trust"]:
        save_trust(base.parent, merged)
    else:
        sys.stdout.write(tomlkit.dumps(merged))
        record_trust(Path(sys.argv[2]), merged)
  '';

  cacheWarning = "Codex browser cache check failed at activation. Restart ChatGPT desktop while signed in to refresh bundled plugins, then restart Codex.";
  browserCacheChecker =
    base: wrapper:
    pkgs.replaceVars ./_browser-cache.py {
      inherit mergeLib wrapper;
      baseConfig = base;
    };

  # Wrapper that assembles config.toml before launching codex.
  # Uses parser-based TOML merge with precedence:
  # base settings < nix-managed projects < user-managed projects < user overrides.
  # Execpolicy is not merged here; Codex loads rules separately from CODEX_HOME/rules/.
  # Re-merges only when the input file hashes change, after codex_trust.py has moved
  # the trust Codex saved to config.toml into the user-managed projects.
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
    tmpDir=${lib.escapeShellArg (import ../_harness-tmp.nix scratchDir)}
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
          -o -name 'trusted-projects.toml.????????' \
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
      for path in ${tomlMergeScript} "$base" "$nixProjects" "$userProjects" "$userOverrides"; do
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

        # Saving trust can change an input, so hash the inputs again before merging them.
        if ${tomlMergePython}/bin/python ${tomlMergeScript} "$base" --save-trust \
          && inputHash="$(hashInputs)" \
          && printf '%s\n' "$inputHash" > "$tmpStamp" \
          && ${tomlMergePython}/bin/python ${tomlMergeScript} "$base" "$tmpStamp" > "$tmpOut"; then
          if [ -s "$tmpOut" ]; then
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
    ${lib.optionalString (baseSettings.mcp_servers ? node_repl) ''
      # Only consume the activation notice at a terminal, never on a protocol stream.
      pending="$cfgDir/runtime/browser-cache-warning"
      if [[ -t 0 && -t 2 && -d "$pending" && "''${CODEX_INTERNAL_ORIGINATOR_OVERRIDE-}" != "Codex Desktop" ]]; then
        echo ${lib.escapeShellArg cacheWarning} >&2
        ${lib.getExe' pkgs.coreutils "rmdir"} -- "$pending" || echo "codex-wrapper: could not clear $pending" >&2
      fi
    ''}
    exec ${lib.getExe codexPkg} --no-daemon "$@"
  '';
in
{
  inherit
    baseConfigFile
    browserCacheChecker
    cacheWarning
    codexWrapped
    nixProjectsFile
    ;
}
