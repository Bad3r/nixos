/*
  Package: video-cache
  Description: Build and maintain a cache of video file durations for filtering and playback.
  Homepage: https://github.com/Bad3r/nixos
  Documentation: https://github.com/Bad3r/nixos/tree/main/packages/video-cache
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Scans directories for video files and caches their durations in TSV format.
    * Updates the cache incrementally.
    * Emits matching videos in depth-first tree order with natural numeric sorting.

  Options:
    --force: Clear cache and rescan all files.
    --quiet: Suppress progress bar and summary output.

  Notes:
    * Writes its cache and error log under `<video_dir>/.cache/`.
*/
_:
let
  VideoCacheModule =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.programs.video-cache.extended;
    in
    {
      options.programs.video-cache.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable video-cache.";
        };

        package = lib.mkPackageOption pkgs "video-cache" { };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ cfg.package ];
      };
    };
in
{
  flake.nixosModules.apps.video-cache = VideoCacheModule;

  perSystem =
    { pkgs, ... }:
    let
      # The locale assertion needs one archive entry, not the full locale set.
      checkLocales = pkgs.glibcLocales.override {
        allLocales = false;
        locales = [ "en_US.UTF-8/UTF-8" ];
      };
      # Fixture files are empty, so the real ffprobe reports no duration for any
      # of them and every path lands in the error log instead of the cache,
      # leaving nothing to order.
      ffprobeStub = pkgs.writeShellApplication {
        name = "ffprobe";
        text = ''
          case "$*" in
            *broken*) ;;
            *) echo "''${STUB_DURATION-120.000000}" ;;
          esac
        '';
      };
      # video-cache execs mpv, so the playlist exists only as an argument
      # vector: everything after --, in order, or a file for a long list.
      mpvStub = pkgs.writeShellApplication {
        name = "mpv";
        text = ''
          seen=0
          for arg in "$@"; do
            if [ "$seen" = 0 ]; then
              case "$arg" in
                --) seen=1 ;;
                --playlist=*) cat "''${arg#*=}" ;;
              esac
              continue
            fi
            printf '%s\n' "$arg"
          done
        '';
      };
      videoCache = pkgs.callPackage ../../packages/video-cache {
        ffmpeg = ffprobeStub;
        mpv = mpvStub;
      };
    in
    {
      # Opts this check into the "Run runtime check suites" step in
      # .github/workflows/check.yml, which is what executes it: the flake-check
      # step only forces drvPaths. passthru rather than a plain attr, since
      # runCommand's second argument is derivationArgs and a plain one would
      # join the derivation hash.
      #
      # Building this is also the only thing that reaches the package's
      # writeShellApplication shellcheck pass, since nothing else in CI builds
      # an overlay-only package.
      checks."apps/video-cache-tree-order" =
        pkgs.runCommand "video-cache-tree-order-check"
          {
            passthru.runtimeCheck = true;
            nativeBuildInputs = with pkgs; [
              coreutils
              diffutils
              glibc.bin
              gnugrep
              gnused
            ];
          }
          (
            ''
              subject=${videoCache}/bin/video-cache
              locale_archive=${checkLocales}/lib/locale/locale-archive

            ''
            + builtins.readFile ../../tests/video-cache/run.sh
          );
    };
}
