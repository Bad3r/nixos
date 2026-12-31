/*
  Package: act
  Description: Run GitHub Actions locally in containers through the Docker API.
  Homepage: https://nektosact.com/
  Documentation: https://nektosact.com/usage/index.html
  Repository: https://github.com/nektos/act

  Summary:
    * Supports platform image mapping, secret injection, and dry-run mode.

  Options:
    -l: List available workflows and jobs.
    -n: Dry-run mode (skip execution).
    -j <job>: Run a specific job.
    -W <path>: Specify workflows directory.
    -P <platform>=<image>: Map a platform to a container image.

  Notes:
    * Fails without a `gh auth token` or a `GITHUB_TOKEN` secret.
*/
_:
let
  ActModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.act.extended;

      act = lib.getExe cfg.package;

      wrappedAct = pkgs.writeShellApplication {
        name = "act";
        # The check reports the OS and version; Nix manages updates.
        runtimeEnv.ACT_DISABLE_VERSION_CHECK = "1";
        text = ''
          act=${act}

        ''
        + builtins.readFile ./_act.sh;
      };
    in
    {
      options.programs.act.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable act.";
        };

        package = lib.mkPackageOption pkgs "act" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ wrappedAct ];

        # The Docker API engine behind /run/docker.sock.
        programs.podman.extended.enable = lib.mkOverride 1050 true;
      };
    };
in
{
  flake.nixosModules.apps.act = ActModule;
}
