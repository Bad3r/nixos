/*
  Package: claude-desktop
  Description: Official desktop application for Claude.
  Homepage: https://claude.ai/
  Documentation: https://support.claude.com/en/articles/10065433-installing-claude-for-desktop
  Repository: nil

  Summary:
    * Provides Claude chat, Cowork, and Claude Code sessions with MCP server and desktop extension support.

  Notes:
    * MCP servers run with the system PATH.
    * Cowork needs read-write /dev/kvm and /dev/vhost-vsock.
    * Stores secrets in GNOME Keyring.
    * Draws the tray icon as the Claude spark in the bar's status text color.
*/
{ inputs, ... }:
{
  flake.nixosModules.apps.claude-desktop =
    {
      config,
      lib,
      pkgs,
      metaOwner,
      ...
    }:
    let
      cfg = config.programs.claude-desktop.extended;
      owner = metaOwner.username;
      # Tray glyph in the bar's status text color.
      trayIcon = config.lib.stylix.colors {
        template = builtins.replaceStrings [ "{{base05-hex}}" ] [ "{{base04-hex}}" ] (
          builtins.readFile ../stylix/icons/claude-spark.svg.mustache
        );
        extension = ".svg";
      };
      themedPackage = cfg.package.override {
        overrideUnwrapped =
          unwrapped:
          unwrapped.overrideAttrs (old: {
            postInstall = (old.postInstall or "") + ''
              resources="$out/lib/claude-desktop/resources"
              size=256
              glyphSize="$((size * 11 / 16))"
              offset="$(((size - glyphSize) / 2))"
              ${pkgs.librsvg}/bin/rsvg-convert \
                --page-width "$size" \
                --page-height "$size" \
                --width "$glyphSize" \
                --height "$glyphSize" \
                --left "$offset" \
                --top "$offset" \
                --keep-aspect-ratio \
                ${trayIcon} > "$resources/TrayIconLinux.png"
              # The app picks one of the two by desktop theme.
              cp "$resources/TrayIconLinux.png" "$resources/TrayIconLinux-Dark.png"
            '';
          });
      };
      package = pkgs.symlinkJoin {
        inherit (themedPackage) name;
        paths = [ themedPackage ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          wrapProgram $out/bin/claude-desktop \
            --prefix PATH : ${lib.makeBinPath [ pkgs.qemu_kvm ]} \
            --add-flags --password-store=gnome-libsecret
        '';
      };
    in
    {
      options.programs.claude-desktop.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable Claude Desktop.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-desktop;
          defaultText = lib.literalExpression "inputs.llm-agents.packages.\${system}.claude-desktop";
          description = "The Claude Desktop package to use.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ package ];

        boot.kernelModules = [ "vhost_vsock" ];

        users.users.${owner}.extraGroups = lib.mkAfter [ "kvm" ];
      };
    };
}
