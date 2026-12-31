/*
  Package: qbittorrent-webui
  Description: Desktop handler that opens a qBittorrent Web UI and hands it torrent files and magnet links through its add dialog.
  Homepage: https://www.qbittorrent.org/
  Documentation: https://github.com/qbittorrent/qBittorrent/wiki/WebUI-API-(qBittorrent-5.0)
  Repository: https://github.com/Bad3r/nixos

  Notes:
    * The qBittorrent service must be able to read the staging directory.
*/
_:
let
  # A callPackage function so the check below can build it against stubs.
  qbittorrentWebuiPackage =
    {
      lib,
      writeShellApplication,
      makeDesktopItem,
      symlinkJoin,
      coreutils,
      jq,
      libnotify,
      xdg-utils,
      url,
      stagingDir,
    }:
    let
      handler = writeShellApplication {
        name = "qbittorrent-webui";
        runtimeInputs = [
          coreutils
          jq
          libnotify
          xdg-utils
        ];
        text = ''
          url=${lib.escapeShellArg url}
          staging=${lib.escapeShellArg stagingDir}

        ''
        + builtins.readFile ./_qbittorrent-webui.sh;
      };

      desktopItem = makeDesktopItem {
        name = "qbittorrent-webui";
        desktopName = "qBittorrent Web UI";
        genericName = "BitTorrent client";
        comment = "Open a torrent file or magnet link in the qBittorrent service's Web UI add dialog";
        exec = "qbittorrent-webui %U";
        icon = "qbittorrent";
        terminal = false;
        categories = [
          "Network"
          "FileTransfer"
          "P2P"
        ];
        mimeTypes = [
          "application/x-bittorrent"
          "x-scheme-handler/magnet"
        ];
      };
    in
    symlinkJoin {
      name = "qbittorrent-webui";
      paths = [
        handler
        desktopItem
      ];
    };

  QbittorrentWebuiModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs."qbittorrent-webui".extended;
    in
    {
      options.programs."qbittorrent-webui".extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable qbittorrent-webui.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.callPackage qbittorrentWebuiPackage { inherit (cfg) url stagingDir; };
          defaultText = lib.literalExpression "generated qbittorrent-webui handler package";
          description = "The qbittorrent-webui package to use.";
        };

        url = lib.mkOption {
          type = lib.types.str;
          description = "Web UI base URL the handler opens.";
        };

        stagingDir = lib.mkOption {
          type = lib.types.str;
          description = "Directory the handler copies torrent files into; the qBittorrent service reads each copy through a `file://` URL, so it must be able to read this path.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps."qbittorrent-webui" = QbittorrentWebuiModule;

  perSystem =
    { pkgs, ... }:
    let
      # Stand-in binaries for xdg-open/notify-send, so the check can assert on
      # what the handler invoked without a real browser or notification bus.
      mkStub =
        name:
        pkgs.writeShellApplication {
          inherit name;
          text = ''
            printf '%s\n' "$@" >>${name}.log
          '';
        };
      handler = pkgs.callPackage qbittorrentWebuiPackage {
        xdg-utils = mkStub "xdg-open";
        libnotify = mkStub "notify-send";
        url = "http://webui.invalid:8989";
        # The build sandbox has no fixed writable absolute path; /proc/self/cwd
        # resolves to the directory the handler runs in.
        stagingDir = "/proc/self/cwd/staging";
      };
      # A failing xdg-open must still notify and exit nonzero, not vanish
      # under errexit past both the notify call and exit "$status".
      handlerFailingOpen = pkgs.callPackage qbittorrentWebuiPackage {
        xdg-utils = pkgs.writeShellApplication {
          name = "xdg-open";
          text = ''
            exit 1
          '';
        };
        libnotify = mkStub "notify-send";
        url = "http://webui.invalid:8989";
        stagingDir = "/proc/self/cwd/staging";
      };
    in
    {
      # Opts this check into the "Run runtime check suites" step in
      # .github/workflows/check.yml; passthru keeps the flag out of the hash.
      checks."apps/qbittorrent-webui-add-dialog" =
        pkgs.runCommand "qbittorrent-webui-add-dialog-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = with pkgs; [
              coreutils
              diffutils
              gnugrep
              jq
            ];
          }
          (
            ''
              subject=${handler}/bin/qbittorrent-webui
              subjectFailingOpen=${handlerFailingOpen}/bin/qbittorrent-webui

            ''
            + builtins.readFile ../../tests/qbittorrent-webui/run.sh
          );
    };
}
