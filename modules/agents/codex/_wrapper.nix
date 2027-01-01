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

  baseConfigFile = tomlFormat.generate "codex-config-base" baseSettings;
  nixProjectsFile = tomlFormat.generate "codex-nix-projects" nixProjectSettings;

  tomlMergePython = pkgs.python3.withPackages (ps: [ ps.tomlkit ]);
  mergeLib = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./codex_merge.py
      ./codex_saved.py
      ./codex_trust.py
    ];
  };
  tomlMergeScript = pkgs.writeText "codex-merge-config.py" ''
    from pathlib import Path
    import sys
    import tomlkit

    sys.path.insert(0, "${mergeLib}")
    from codex_merge import merged_config
    from codex_saved import keep_saved
    from codex_trust import record, save_trust

    base = Path(sys.argv[1])
    merged = merged_config(base, base.parent)
    if sys.argv[2:] == ["--save-trust"]:
        save_trust(base.parent, merged)
    else:
        comments = record(sys.argv[2], merged) + keep_saved(base.parent, merged)
        sys.stdout.write(tomlkit.dumps(merged) + comments)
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
  # the trust Codex saved to config.toml into the user-managed projects. codex_saved.py
  # carries Codex's other saved choices over, below every input.
  codexWrapped = pkgs.writeShellScriptBin "codex" (
    ''
      ${envExports}

      defaultConfigDir=${lib.escapeShellArg configDir}
      defaultHome=${lib.escapeShellArg homeDir}
      tmpDir=${lib.escapeShellArg (import ../_harness-tmp.nix scratchDir)}
      coreutils=${lib.getBin pkgs.coreutils}/bin
      findBin=${lib.getExe' pkgs.findutils "find"}
      mergePython=${tomlMergePython}/bin/python
      mergeScript=${tomlMergeScript}
      nssWrapperLib=${pkgs.nss_wrapper}/lib/libnss_wrapper.so
      controlledBash=${codexBashWrapper}/bin/bash
      cacheWarning=${
        lib.escapeShellArg (lib.optionalString (baseSettings.mcp_servers ? node_repl) cacheWarning)
      }
      codexBin=${lib.getExe codexPkg}

    ''
    + builtins.readFile ./_wrapper.sh
  );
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
