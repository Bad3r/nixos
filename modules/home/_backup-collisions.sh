# Create backup directory with timestamp
backupDir="$HOME/.config/home-manager/backups/$(date +%Y%m%d_%H%M%S)"

# List of files that might cause collisions
files=(
  "$HOME/.config/gtk-2.0/gtkrc"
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
for file in "${files[@]}"; do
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

  for file in "${files[@]}"; do
    if [[ -e "$file" && ! -L "$file" ]]; then
      # Create parent directory structure in backup
      relPath="${file#"$HOME"/}"
      backupFile="$backupDir/$relPath"
      run mkdir -p "$(dirname "$backupFile")"

      # Move the file to backup
      echo "  $action: $file"
      run mv -- "$file" "$backupFile"
    fi
  done

  if [[ -v DRY_RUN ]]; then
    echo "The files above stay in place, so checkLinkTargets may report them as collisions and stop; a live run moves them first."
  else
    echo "Backup completed. Files saved to: $backupDir"
  fi
fi
