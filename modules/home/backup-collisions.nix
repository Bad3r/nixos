{ inputs, ... }:
let
  backupCollisionsData = builtins.readFile ./_backup-collisions.sh;
in
{
  flake.homeManagerModules.base = {
    # Enable automatic backup of existing files when Home Manager encounters collisions
    home.activation.backupCollisions = {
      # This script runs before the checkLinkTargets phase
      before = [ "checkLinkTargets" ];
      after = [ ];
      data = backupCollisionsData;
    };
  };

  perSystem =
    { pkgs, ... }:
    let
      script = pkgs.writeText "backup-collisions.sh" backupCollisionsData;
    in
    {
      checks."home/backup-collisions" =
        pkgs.runCommandLocal "home-backup-collisions-check" { passthru.runtimeCheck = true; }
          ''
            set -euo pipefail
            hm_lib=${inputs.home-manager}/lib/bash/home-manager.sh
            work="$TMPDIR/backup-collisions-check"
            mkdir -p "$work"

            fail() {
              echo "home/backup-collisions: $*" >&2
              exit 1
            }

            run_script() {
              local home_dir="$1"
              local dry_mode="$2"
              (
                set -euo pipefail
                # shellcheck source=/dev/null
                source "$hm_lib"
                export HOME="$home_dir"
                case "$dry_mode" in
                  1) export DRY_RUN=1 ;;
                  empty) export DRY_RUN="" ;;
                  unset) unset DRY_RUN || true ;;
                esac
                # shellcheck source=/dev/null
                source ${script}
              )
            }

            for mode in 1 empty; do
              h="$work/dry-$mode"
              mkdir -p "$h/.config/gtk-2.0" "$h/.config/gtk-3.0"
              printf 'gtk\n' > "$h/.config/gtk-3.0/gtk.css"
              printf 'rc\n' > "$h/.config/gtk-2.0/gtkrc"

              output="$(run_script "$h" "$mode")"
              [[ -f "$h/.config/gtk-2.0/gtkrc" ]] || fail "dry-$mode moved .config/gtk-2.0/gtkrc"
              [[ -f "$h/.config/gtk-3.0/gtk.css" ]] || fail "dry-$mode moved gtk.css"
              [[ ! -e "$h/.config/home-manager/backups" ]] || fail "dry-$mode created backups dir"
              [[ "$output" != *"Backing up"* ]] || fail "dry-$mode claimed 'Backing up': $output"
              [[ "$output" != *"Backup completed"* ]] || fail "dry-$mode claimed 'Backup completed': $output"
              [[ "$output" == *"Would back up existing configuration files to "* ]] || fail "dry-$mode missing dry-run header: $output"
              [[ "$output" == *"  Would back up: $h/.config/gtk-2.0/gtkrc"* ]] || fail "dry-$mode missing .config/gtk-2.0/gtkrc line: $output"
              [[ "$output" == *"  Would back up: $h/.config/gtk-3.0/gtk.css"* ]] || fail "dry-$mode missing gtk.css line: $output"
              [[ "$output" == *"mv -- "* ]] || fail "dry-$mode missing mv command: $output"
            done

            h="$work/live-[a]*?"
            mkdir -p "$h/.config/gtk-2.0" "$h/.config/gtk-3.0"
            printf 'gtk\n' > "$h/.config/gtk-3.0/gtk.css"
            printf 'rc\n' > "$h/.config/gtk-2.0/gtkrc"

            output="$(run_script "$h" unset)"
            [[ ! -e "$h/.config/gtk-2.0/gtkrc" ]] || fail "live did not move .config/gtk-2.0/gtkrc"
            [[ ! -e "$h/.config/gtk-3.0/gtk.css" ]] || fail "live did not move gtk.css"
            backups=("$h/.config/home-manager/backups/"*)
            [[ "''${#backups[@]}" -eq 1 && -d "''${backups[0]}" ]] || fail "expected one backup dir"
            backup_dir="''${backups[0]}"
            [[ -f "$backup_dir/.config/gtk-2.0/gtkrc" ]] || fail "live .config/gtk-2.0/gtkrc not at expected path under $backup_dir"
            [[ -f "$backup_dir/.config/gtk-3.0/gtk.css" ]] || fail "live gtk.css not at expected path under $backup_dir"
            [[ "$output" == *"Backing up existing configuration files to "* ]] || fail "live missing header"
            [[ "$output" == *"  Backing up: $h/.config/gtk-2.0/gtkrc"* ]] || fail "live missing .config/gtk-2.0/gtkrc line"
            [[ "$output" == *"Backup completed. Files saved to: "* ]] || fail "live missing completion line"

            h="$work/clean"
            mkdir -p "$h/.config/gtk-2.0"
            ln -s /nonexistent "$h/.config/gtk-2.0/gtkrc"
            output="$(run_script "$h" 1)"
            [[ -z "$output" ]] || fail "clean dry run printed unexpected output: $output"
            [[ -L "$h/.config/gtk-2.0/gtkrc" ]] || fail "clean dry run touched symlink"

            touch "$out"
          '';
    };
}
