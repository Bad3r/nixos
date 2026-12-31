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
          ''
            subject=${videoCache}/bin/video-cache
            locale_archive=${checkLocales}/lib/locale/locale-archive

            set -o errexit -o nounset -o pipefail

            export HOME="$PWD/home"
            mkdir -p "$HOME"

            fixture="$PWD/fixture"
            mkdir -p "$fixture/Show A/extras" "$fixture/The Office" "$fixture/clips"

            run99=$(printf '%099d' 0)
            run99=''${run99//0/9}
            run100=$(printf '%0100d' 0)
            run100=''${run100//0/9}
            long99="Show A/ep''${run99}.mkv"
            long100="Show A/ep''${run100}.mkv"
            tab_name=$'Tab\tName.mp4'
            leading_tab_name=$'\tleading-tab.mp4'

            # Each name isolates one failure mode of a flat path sort: ep2/ep10
            # the numeric one, "Show A" against "Show A.mp4" the
            # directory-versus-sibling one, "The Office" against "the-100.mp4"
            # the case-and-punctuation one, the long runs the natural-number
            # length boundary, and both tab names the cache record round-trip.
            for f in \
              "Alpha.mp4" "Show A.mp4" "the-100.mp4" "zebra.mp4" \
              "Show A/ep2.mkv" "Show A/ep10.mkv" "Show A/extras/bloopers.mkv" \
              "The Office/s01e09.mkv" "The Office/s01e10.mkv" \
              "clips/a.mp4" "clips/b.mp4" "notes.txt" "$long99" "$long100" \
              "$tab_name" "$leading_tab_name"; do
              : >"$fixture/$f"
            done

            printf '%s\n' \
              "$leading_tab_name" \
              'Alpha.mp4' \
              'clips/a.mp4' \
              'clips/b.mp4' \
              'Show A/ep2.mkv' \
              'Show A/ep10.mkv' \
              "$long99" \
              "$long100" \
              'Show A/extras/bloopers.mkv' \
              'Show A.mp4' \
              "$tab_name" \
              'The Office/s01e09.mkv' \
              'The Office/s01e10.mkv' \
              'the-100.mp4' \
              'zebra.mp4' \
              >expected

            playlist() {
              "$subject" --path "$fixture" "$@" --quiet | sed "s|^$fixture/||"
            }

            # 1. Fresh scan: fd discovery order must not reach the playlist.
            playlist >actual-scan
            if ! diff -u expected actual-scan; then
              echo "fresh scan did not produce tree order" >&2
              exit 1
            fi

            # The ordering is pinned inside the package, not just by this
            # sandbox's unset locale environment.
            (
              export LOCALE_ARCHIVE="$locale_archive"
              export LC_ALL=en_US.UTF-8
              if [[ "$(locale charmap)" != UTF-8 ]]; then
                echo "en_US.UTF-8 locale is unavailable in the check environment" >&2
                exit 1
              fi
              playlist >actual-locale
            )
            if ! diff -u expected actual-locale; then
              echo "playlist order depends on the caller's locale" >&2
              exit 1
            fi

            # 2. An existing cache in arbitrary order must be rewritten, and the
            #    duration filter must not reorder what survives it. Every path
            #    is already cached, so this run reaches no ffprobe.
            cache="$fixture/.cache/video-durations.tsv"
            printf '600\t%s\n' \
              "$fixture/zebra.mp4" \
              "$fixture/Show A/ep10.mkv" \
              "$fixture/$long99" \
              "$fixture/$long100" \
              "$fixture/Alpha.mp4" \
              "$fixture/Show A.mp4" \
              "$fixture/Show A/ep2.mkv" \
              "$fixture/The Office/s01e10.mkv" \
              "$fixture/clips/b.mp4" \
              "$fixture/The Office/s01e09.mkv" \
              "$fixture/Show A/extras/bloopers.mkv" \
              "$fixture/clips/a.mp4" \
              "$fixture/$tab_name" \
              "$fixture/$leading_tab_name" \
              "$fixture/the-100.mp4" \
              >"$cache"

            cache_mode=$(stat -c '%a' "$cache")
            foreign_tmp="$PWD/foreign-tmp"
            mkdir -p "$foreign_tmp"
            TMPDIR="$foreign_tmp" playlist -d 600 >actual-seeded
            if ! diff -u expected actual-seeded; then
              echo "a pre-existing cache was not rewritten into tree order" >&2
              exit 1
            fi
            if [[ "$(stat -c '%a' "$cache")" != "$cache_mode" ]]; then
              echo "cache mode changed during replacement" >&2
              exit 1
            fi
            tab_cache_line=$(printf '600\t%s' "$fixture/$tab_name")
            if ! grep -Fqx -- "$tab_cache_line" "$cache"; then
              echo "tab-containing cache record was not preserved" >&2
              exit 1
            fi
            leading_tab_cache_line=$(printf '600\t%s' "$fixture/$leading_tab_name")
            if ! grep -Fqx -- "$leading_tab_cache_line" "$cache"; then
              echo "leading-tab cache record was not preserved" >&2
              exit 1
            fi
            for temp_file in "$fixture"/.cache/.video-durations.*; do
              if [[ -e "$temp_file" ]]; then
                echo "cache replacement leaked a temporary file" >&2
                exit 1
              fi
            done
            for temp_file in "$foreign_tmp"/.video-durations.*; do
              if [[ -e "$temp_file" ]]; then
                echo "cache replacement ignored its cache-directory template" >&2
                exit 1
              fi
            done

            # 3. The rewrite is a fixpoint: a second pass must not move a line
            # or make the tab-containing file look new again.
            cp "$cache" pass1.tsv
            playlist >/dev/null
            if ! diff -u pass1.tsv "$cache"; then
              echo "the cache sort is not idempotent" >&2
              exit 1
            fi

            # 3b. Exercise both cache-pruning rejection paths. The malformed
            # record names an existing file so removing the no-tab guard cannot
            # be masked by the missing-file branch.
            rm -- "$fixture/clips/b.mp4"
            malformed_path="$fixture/malformed-no-tab"
            : >"$malformed_path"
            printf '%s\n' "$malformed_path" >>"$cache"
            playlist >/dev/null
            if grep -Fq -- "$fixture/clips/b.mp4" "$cache"; then
              echo "a deleted file was not pruned from the cache" >&2
              exit 1
            fi
            if grep -Fqx -- "$malformed_path" "$cache"; then
              echo "a record without a tab delimiter was not rejected" >&2
              exit 1
            fi
            if ! grep -Fqx -- "$leading_tab_cache_line" "$cache"; then
              echo "pruning dropped or reprobed an unrelated record" >&2
              exit 1
            fi

            # 4. A failed cache read must leave the original record and remove
            # the replacement file created before the failure.
            failure_fixture="$PWD/failure-fixture"
            mkdir -p "$failure_fixture/.cache"
            : >"$failure_fixture/failed.mp4"
            failure_cache="$failure_fixture/.cache/video-durations.tsv"
            printf '600\t%s\n' "$failure_fixture/failed.mp4" >"$failure_cache"
            cp "$failure_cache" failure-cache.before
            chmod 000 "$failure_cache"
            if "$subject" --path "$failure_fixture" --quiet >failure.out 2>failure.err; then
              echo "an unreadable cache unexpectedly succeeded" >&2
              exit 1
            fi
            chmod 600 "$failure_cache"
            if ! cmp -s failure-cache.before "$failure_cache"; then
              echo "a failed cache update changed the original record" >&2
              exit 1
            fi
            for temp_file in "$failure_fixture"/.cache/.video-durations.*; do
              if [[ -e "$temp_file" ]]; then
                echo "failed cache update leaked a temporary file" >&2
                exit 1
              fi
            done

            # 5. Duration parsing handles zero-padded values in base 10.
            duration_fixture="$PWD/duration-fixture"
            mkdir -p "$duration_fixture/.cache"
            : >"$duration_fixture/nine.mp4"
            : >"$duration_fixture/ten.mp4"
            duration_cache="$duration_fixture/.cache/video-durations.tsv"
            printf '540\t%s/nine.mp4\n600\t%s/ten.mp4\n' \
              "$duration_fixture" "$duration_fixture" >"$duration_cache"
            duration_playlist() {
              "$subject" --path "$duration_fixture" "$@" --quiet \
                | sed "s|^$duration_fixture/||"
            }

            printf '%s\n' 'nine.mp4' 'ten.mp4' >duration-both
            printf '%s\n' 'ten.mp4' >duration-ten

            duration_playlist -d 08m >actual-d-08m
            if ! diff -u duration-both actual-d-08m; then
              echo "-d 08m did not match nine.mp4 and ten.mp4" >&2
              exit 1
            fi
            duration_playlist -d 010m >actual-d-010m
            if ! diff -u duration-ten actual-d-010m; then
              echo "-d 010m did not parse as 600 seconds" >&2
              exit 1
            fi
            duration_playlist -d :010m >actual-d-max-010m
            if ! diff -u duration-both actual-d-max-010m; then
              echo "-d :010m did not parse as 600 seconds" >&2
              exit 1
            fi
            if duration_playlist -d 08h >actual-d-08h.out 2>actual-d-08h.err; then
              echo "-d 08h unexpectedly matched a video" >&2
              exit 1
            fi
            if grep -Fq "value too great for base" actual-d-08h.err \
              || ! grep -Fq "No videos matched." actual-d-08h.err; then
              echo "-d 08h failed with an unexpected error" >&2
              cat actual-d-08h.err >&2
              exit 1
            fi
            duration_playlist -d 010s >actual-d-010s
            if ! diff -u duration-both actual-d-010s; then
              echo "-d 010s did not match nine.mp4 and ten.mp4" >&2
              exit 1
            fi
            if duration_playlist -d 9223372036854775808 \
              >actual-d-i64.out 2>actual-d-i64.err; then
              echo "-d 9223372036854775808 unexpectedly matched a video" >&2
              exit 1
            fi
            if ! grep -Fq "No videos matched." actual-d-i64.err; then
              echo "-d 9223372036854775808 failed with an unexpected error" >&2
              cat actual-d-i64.err >&2
              exit 1
            fi
            duration_playlist -d :9223372036854775808 >actual-d-max-i64
            if ! diff -u duration-both actual-d-max-i64; then
              echo "-d :9223372036854775808 did not match nine.mp4 and ten.mp4" >&2
              exit 1
            fi
            if duration_playlist -d 18446744073709551616 \
              >actual-d-u64.out 2>actual-d-u64.err; then
              echo "-d 18446744073709551616 unexpectedly matched a video" >&2
              exit 1
            fi
            if ! grep -Fq "No videos matched." actual-d-u64.err; then
              echo "-d 18446744073709551616 failed with an unexpected error" >&2
              cat actual-d-u64.err >&2
              exit 1
            fi
            # Both products exceed 64 bits, and the first would wrap to a negative number.
            for huge in 153722867280912931m 9999999999999999999h; do
              if duration_playlist -d "$huge" >actual-d-huge.out 2>actual-d-huge.err; then
                echo "-d $huge unexpectedly matched a video" >&2
                exit 1
              fi
              if ! grep -Fq "No videos matched." actual-d-huge.err; then
                echo "-d $huge failed with an unexpected error" >&2
                cat actual-d-huge.err >&2
                exit 1
              fi
              duration_playlist -d ":$huge" >actual-d-max-huge
              if ! diff -u duration-both actual-d-max-huge; then
                echo "-d :$huge did not match nine.mp4 and ten.mp4" >&2
                exit 1
              fi
            done
            (
              export LOCALE_ARCHIVE="$locale_archive"
              export LC_ALL=en_US.UTF-8
              for bad_dur in '٠٨m' '²'; do
                if duration_playlist -d "$bad_dur" \
                  >actual-d-locale.out 2>actual-d-locale.err; then
                  echo "-d $bad_dur unexpectedly succeeded under en_US.UTF-8" >&2
                  exit 1
                fi
                if ! grep -Fq "invalid duration '$bad_dur'" actual-d-locale.err; then
                  echo "-d $bad_dur failed with an unexpected error under en_US.UTF-8" >&2
                  cat actual-d-locale.err >&2
                  exit 1
                fi
              done
            )

            # 6. Empty duration ranges are rejected and repeated -d resets bounds.
            if duration_playlist -d : >actual-d-colon.out 2>actual-d-colon.err; then
              echo "-d : unexpectedly succeeded" >&2
              exit 1
            fi
            if ! grep -Fq "invalid duration range" actual-d-colon.err; then
              echo "-d : failed with an unexpected error" >&2
              cat actual-d-colon.err >&2
              exit 1
            fi
            duration_playlist -d 15m -d :10m >actual-d-reset-min
            if ! diff -u duration-both actual-d-reset-min; then
              echo "-d 15m -d :10m kept the previous lower bound" >&2
              exit 1
            fi
            duration_playlist -d 1m:5m -d 10m >actual-d-reset-max
            if ! diff -u duration-ten actual-d-reset-max; then
              echo "-d 1m:5m -d 10m kept the previous upper bound" >&2
              exit 1
            fi

            # 7. Missing option values and explicit empty paths fail cleanly.
            for flag in -p --path -d --duration; do
              if "$subject" "$flag" >missing-flag.out 2>missing-flag.err; then
                echo "$flag without a value unexpectedly succeeded" >&2
                exit 1
              fi
              if grep -Fq "unbound variable" missing-flag.err \
                || ! grep -Fq -- "$flag" missing-flag.err; then
                echo "$flag without a value failed with an unexpected error" >&2
                cat missing-flag.err >&2
                exit 1
              fi
            done
            if VID_DIR="$duration_fixture" "$subject" -p "" --quiet \
              >empty-path.out 2>empty-path.err; then
              echo "-p \"\" unexpectedly fell back to VID_DIR" >&2
              exit 1
            fi
            if ! grep -Fq "Directory does not exist" empty-path.err; then
              echo "-p \"\" failed with an unexpected error" >&2
              cat empty-path.err >&2
              exit 1
            fi

            # 8. A video that changed is probed again, an unchanged one is not.
            changed_fixture="$PWD/changed-fixture"
            changed_cache="$changed_fixture/.cache/video-durations.tsv"
            mkdir -p "$changed_fixture"
            : >"$changed_fixture/changed.mp4"
            : >"$changed_fixture/same.mp4"
            "$subject" --path "$changed_fixture" --quiet >/dev/null
            touch -d '+1 second' "$changed_fixture/changed.mp4"
            STUB_DURATION=30 "$subject" --path "$changed_fixture" --quiet >/dev/null
            printf '%s\t%s\n' 30 "$changed_fixture/changed.mp4" 120.000000 "$changed_fixture/same.mp4" >expected-changed
            if ! diff -u expected-changed "$changed_cache"; then
              echo "the wrong videos were probed again" >&2
              exit 1
            fi

            # An interrupted scan leaves a cache that is newer than the change.
            touch -d '+2 seconds' "$changed_fixture/changed.mp4"
            touch -d '+3 seconds' "$changed_cache"
            STUB_DURATION=40 "$subject" --path "$changed_fixture" --quiet >/dev/null
            if ! grep -Fqx -- "$(printf '40\t%s' "$changed_fixture/changed.mp4")" "$changed_cache"; then
              echo "an interrupted scan hid a changed video" >&2
              exit 1
            fi

            # 9. Duplicate records, which two scans at once leave, are dropped.
            touch -d '-1 minute' "$changed_fixture/changed.mp4" "$changed_fixture/same.mp4"
            printf '60\t%s\n' "$changed_fixture/same.mp4" >>"$changed_cache"
            "$subject" --path "$changed_fixture" --quiet >actual-duplicates
            printf '%s\n' "$changed_fixture/changed.mp4" "$changed_fixture/same.mp4" >expected-duplicates
            if ! diff -u expected-duplicates actual-duplicates; then
              echo "a duplicate record plays a video twice" >&2
              exit 1
            fi

            # 10. The error log names only videos that failed in the last scan.
            : >"$changed_fixture/broken.mp4"
            "$subject" --path "$changed_fixture" --quiet >/dev/null 2>&1
            if ! grep -Fqx -- "$changed_fixture/broken.mp4" "$changed_fixture/.cache/video-errors.log"; then
              echo "a failed video is not in the error log" >&2
              exit 1
            fi
            rm -- "$changed_fixture/broken.mp4"
            "$subject" --path "$changed_fixture" --quiet >/dev/null 2>&1
            if [[ -s "$changed_fixture/.cache/video-errors.log" ]]; then
              echo "the error log still names a deleted video" >&2
              exit 1
            fi

            # 11. A library whose paths exceed the argument limit still plays.
            # The smaller stack lowers that limit.
            large_dir="$PWD/large-fixture/$(printf '%0200d' 0)"
            mkdir -p "$large_dir" "$PWD/large-fixture/.cache"
            for i in {0001..1500}; do
              : >"$large_dir/$i.mp4"
              printf '120\t%s\n' "$large_dir/$i.mp4"
            done >"$PWD/large-fixture/.cache/video-durations.tsv"
            (
              ulimit -s 1024
              "$subject" --path "$PWD/large-fixture" --quiet >actual-large
            )
            if ! diff -q <(printf '%s\n' "$large_dir"/*.mp4) actual-large; then
              echo "a large library did not play completely" >&2
              exit 1
            fi

            touch "$out"
          '';
    };
}
