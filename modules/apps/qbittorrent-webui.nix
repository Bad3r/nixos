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
          ''
            subject=${handler}/bin/qbittorrent-webui
            subjectFailingOpen=${handlerFailingOpen}/bin/qbittorrent-webui

            set -o errexit -o nounset -o pipefail
            # An unmatched glob would otherwise stay a literal string and
            # inflate the count below, masking a stage() regression.
            shopt -s nullglob

            mkdir staging
            printf 'd8:announce0:e' >'a b%.torrent'
            magnet='magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=a%26b&tr=udp%3A%2F%2Ft.invalid'

            # A launcher passes a file:// URI, a magnet, and a path that does not
            # exist; the missing one is reported without dropping the others.
            rc=0
            "$subject" "file://$PWD/a%20b%25.torrent" "$magnet" missing.torrent || rc=$?
            if [ "$rc" -ne 1 ]; then
              echo "expected exit 1 for the missing file, got $rc" >&2
              exit 1
            fi
            grep -qxF 'Failed to stage missing.torrent in /proc/self/cwd/staging' notify-send.log

            rc=0
            "$subject" -missing.torrent 2>dash.err || rc=$?
            if [ "$rc" -ne 1 ]; then
              echo "expected exit 1 for the leading-dash missing file, got $rc" >&2
              exit 1
            fi
            if grep -Fq 'basename:' dash.err; then
              echo "basename parsed -missing.torrent as an option" >&2
              cat dash.err >&2
              exit 1
            fi
            grep -qxF 'Failed to stage -missing.torrent in /proc/self/cwd/staging' notify-send.log

            opened=$(cat xdg-open.log)
            prefix='http://webui.invalid:8989/#download='
            fragment=''${opened#"$prefix"}
            if [ "$fragment" = "$opened" ]; then
              echo "the handler opened $opened, not a #download= link" >&2
              exit 1
            fi
            jq -rn --arg fragment "$fragment" '$fragment | @urid' >links

            staged=$(head -n 1 links)
            staged=''${staged#file://}
            printf '%s\n' "file://$staged" "$magnet" | diff - links
            cmp 'a b%.torrent' "$staged"
            [ "$(stat -c %a "$staged")" = 640 ]
            copies=(staging/*)
            [ "''${#copies[@]}" = 1 ]

            rm xdg-open.log
            "$subject"
            [ "$(cat xdg-open.log)" = http://webui.invalid:8989 ]

                        for args in "" "$magnet"; do
              rm -f notify-send.log
              rc=0
              "$subjectFailingOpen" ''${args:+"$args"} || rc=$?
              if [ "$rc" -ne 1 ]; then
                echo "expected exit 1 when xdg-open fails for '$args', got $rc" >&2
                exit 1
              fi
              grep -qxF 'Failed to open the Web UI at http://webui.invalid:8989' notify-send.log
            done

            touch "$out"
          '';
    };
}
