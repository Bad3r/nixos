/*
  Package: podman-desktop
  Description: Graphical tool for developing on containers and Kubernetes.
  Homepage: https://podman-desktop.io/
  Documentation: https://podman-desktop.io/docs/intro
  Repository: https://github.com/podman-desktop/podman-desktop

  Summary:
    * Manages containers, images, pods, volumes, and Kubernetes resources from a desktop UI.
*/
_:
let
  PodmanDesktopModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."podman-desktop".extended;
    in
    {
      options.programs."podman-desktop".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Podman Desktop.";
        };

        package = lib.mkPackageOption pkgs "podman-desktop" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];

        environment.etc = {
          # `telemetry.check` marks the first-start telemetry question as answered.
          "podman-desktop/default-settings.json".text = builtins.toJSON {
            "telemetry.enabled" = false;
            "telemetry.check" = true;
          };
          "podman-desktop/locked.json".text = builtins.toJSON { locked = [ "telemetry.enabled" ]; };
        };

        programs.podman.extended.enable = lib.mkOverride 1050 true;
      };
    };
in
{
  flake.nixosModules.apps."podman-desktop" = PodmanDesktopModule;
}
