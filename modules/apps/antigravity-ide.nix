/*
  Package: antigravity-ide
  Description: Agentic development platform IDE from Google, built on VS Code.
  Homepage: https://antigravity.google/product/antigravity-ide
  Documentation: https://antigravity.google/docs
  Repository: nil

  Summary:
    * Provides the `antigravity-ide` desktop IDE from nixpkgs.
    * Integrates editor, terminal, browser, and autonomous coding agent workflows.
*/
_:
let
  AntigravityIdeModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."antigravity-ide".extended;
    in
    {
      options.programs."antigravity-ide".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable antigravity-ide.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.antigravity-ide.override {
            # The i3 session reports no desktop Electron recognizes, so safeStorage skips the Secret Service.
            commandLineArgs = "--password-store=gnome-libsecret";
          };
          defaultText = lib.literalExpression "pkgs.antigravity-ide (with --password-store=gnome-libsecret)";
          description = "The antigravity-ide package to install.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];

        # The IDE keeps VS Code's Linux policy path. vscode-fhs cannot see this
        # file from its sandbox, so its settings carry the same values.
        environment.etc."vscode/policy.json".text = builtins.toJSON {
          TelemetryLevel = "off";
          EnableFeedback = false;
        };
      };
    };
in
{
  nixpkgs.allowedUnfreePackages = [ "antigravity-ide" ];
  flake.nixosModules.apps."antigravity-ide" = AntigravityIdeModule;
}
