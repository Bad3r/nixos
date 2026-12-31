{ rootPath, ... }:
{
  perSystem =
    {
      lib,
      pkgs,
      ...
    }:
    let
      isBinary = pkgs.writeText "gitleaks-is-binary.py" ''
        import sys

        with open(sys.argv[1], "rb") as source:
            print("binary" if b"\0" in source.read(8000) else "text")
      '';

      # Runs git for gitleaks and notes how git log ended, which gitleaks
      # drops. Its other calls may fail, as in a repository without a remote.
      gitRecorder = pkgs.writeShellScriptBin "git" ''
        case " $* " in *" log -p "*) ;; *) exec ${lib.getExe pkgs.git} "$@" ;; esac
        exec 9>"$GITLEAKS_GIT_STATUS"
        status=0
        ${lib.getExe pkgs.git} "$@" 9>&- || status=$?
        echo "$status" >&9
        exit "$status"
      '';

      # Listed from the tree rather than restated: gitleaks-guards.nix lists
      # the same configs for its managed-config contract, and
      # gitleaks-allowlist-scope.nix derives managedGitleaksFiles the same
      # way. A third managed config left out of a hand-typed copy here would
      # never be checked for presence; for a gitlink pass, which never
      # executes in CI, its absence would produce no error and no diagnostic,
      # so the run would stay green with the config that governs that pass
      # gone from the tree.
      managedConfigNames = map (n: ".gitleaks/${n}") (
        lib.filter (lib.hasSuffix ".toml") (lib.attrNames (builtins.readDir (rootPath + "/.gitleaks")))
      );
    in
    {
      packages.hook-gitleaks = pkgs.writeShellApplication {
        name = "hook-gitleaks";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gitleaks
          pkgs.git
          pkgs.python3
        ];
        text = ''
          is_binary_script=${isBinary}
          recorded_script=${./_gitleaks-recorded.py}
          git_recorder=${gitRecorder}
          managed_configs=(${lib.escapeShellArgs managedConfigNames})

        ''
        + builtins.readFile ./_gitleaks.sh;
      };
    };
}
