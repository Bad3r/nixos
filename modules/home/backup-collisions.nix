{ inputs, ... }:
let
  backupCollisionsData = ''
    # Create backup directory with timestamp
    backupDir="$HOME/.config/home-manager/backups/$(date +%Y%m%d_%H%M%S)"

    # List of files that might cause collisions
    files=(
      "$HOME/.gtkrc-2.0"
      "$HOME/.mozilla/firefox/profiles.ini"
      "$HOME/.config/gtk-3.0/gtk.css"
      "$HOME/.config/gtk-3.0/settings.ini"
      "$HOME/.config/gtk-4.0/gtk.css"
      "$HOME/.config/gtk-4.0/settings.ini"
      "$HOME/.Xresources"
      "$HOME/.config/kitty/kitty.conf"
    )

    # Check if any files need backing up
    needsBackup=false
    for file in "''${files[@]}"; do
      if [[ -e "$file" && ! -L "$file" ]]; then
        needsBackup=true
        break
      fi
    done

    # Create backup if needed
    if $needsBackup; then
      action="Backing up"
      if [[ -v DRY_RUN ]]; then
        action="Would back up"
      fi
      echo "$action existing configuration files to $backupDir"
      run mkdir -p "$backupDir"

      for file in "''${files[@]}"; do
        if [[ -e "$file" && ! -L "$file" ]]; then
          # Create parent directory structure in backup
          relPath="''${file#"$HOME"/}"
          backupFile="$backupDir/$relPath"
          run mkdir -p "$(dirname "$backupFile")"

          # Move the file to backup
          echo "  $action: $file"
          run mv -- "$file" "$backupFile"
        fi
      done

      if [[ ! -v DRY_RUN ]]; then
        echo "Backup completed. Files saved to: $backupDir"
      fi
    fi
  '';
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
              mkdir -p "$h/.config/gtk-3.0"
              printf 'gtk\n' > "$h/.config/gtk-3.0/gtk.css"
              printf 'rc\n' > "$h/.gtkrc-2.0"

              output="$(run_script "$h" "$mode")"
              [[ -f "$h/.gtkrc-2.0" ]] || fail "dry-$mode moved .gtkrc-2.0"
              [[ -f "$h/.config/gtk-3.0/gtk.css" ]] || fail "dry-$mode moved gtk.css"
              [[ ! -e "$h/.config/home-manager/backups" ]] || fail "dry-$mode created backups dir"
              [[ "$output" != *"Backing up"* ]] || fail "dry-$mode claimed 'Backing up': $output"
              [[ "$output" != *"Backup completed"* ]] || fail "dry-$mode claimed 'Backup completed': $output"
              [[ "$output" == *"Would back up existing configuration files to "* ]] || fail "dry-$mode missing dry-run header: $output"
              [[ "$output" == *"  Would back up: $h/.gtkrc-2.0"* ]] || fail "dry-$mode missing .gtkrc-2.0 line: $output"
              [[ "$output" == *"  Would back up: $h/.config/gtk-3.0/gtk.css"* ]] || fail "dry-$mode missing gtk.css line: $output"
              [[ "$output" == *"mv -- "* ]] || fail "dry-$mode missing mv command: $output"
            done

            h="$work/live-[a]*?"
            mkdir -p "$h/.config/gtk-3.0"
            printf 'gtk\n' > "$h/.config/gtk-3.0/gtk.css"
            printf 'rc\n' > "$h/.gtkrc-2.0"

            output="$(run_script "$h" unset)"
            [[ ! -e "$h/.gtkrc-2.0" ]] || fail "live did not move .gtkrc-2.0"
            [[ ! -e "$h/.config/gtk-3.0/gtk.css" ]] || fail "live did not move gtk.css"
            backups=("$h/.config/home-manager/backups/"*)
            [[ "''${#backups[@]}" -eq 1 && -d "''${backups[0]}" ]] || fail "expected one backup dir"
            backup_dir="''${backups[0]}"
            [[ -f "$backup_dir/.gtkrc-2.0" ]] || fail "live .gtkrc-2.0 not at expected path under $backup_dir"
            [[ -f "$backup_dir/.config/gtk-3.0/gtk.css" ]] || fail "live gtk.css not at expected path under $backup_dir"
            [[ "$output" == *"Backing up existing configuration files to "* ]] || fail "live missing header"
            [[ "$output" == *"  Backing up: $h/.gtkrc-2.0"* ]] || fail "live missing .gtkrc-2.0 line"
            [[ "$output" == *"Backup completed. Files saved to: "* ]] || fail "live missing completion line"

            h="$work/clean"
            mkdir -p "$h"
            ln -s /nonexistent "$h/.gtkrc-2.0"
            output="$(run_script "$h" 1)"
            [[ -z "$output" ]] || fail "clean dry run printed unexpected output: $output"
            [[ -L "$h/.gtkrc-2.0" ]] || fail "clean dry run touched symlink"

            touch "$out"
          '';
    };
}
