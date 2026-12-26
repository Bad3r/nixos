# The agent scratch root: sessions/<root session id> (each agent shell's TMPDIR),
# sessions/.harness (the agent processes' TMPDIR), and named topic dirs. Only
# sessions/ and the trash expire.
{
  config,
  lib,
  metaOwner,
  ...
}:
let
  mountGateFor =
    config.flake.lib.nixos._localMirrorsMountGate
      or (throw "modules/git/mirror-root.nix no longer exports flake.lib.nixos._localMirrorsMountGate");
  inherit (config.flake.lib.agents) scratchDir;
  harnessTmp = import ./_harness-tmp.nix scratchDir;
in
{
  options.flake.lib.agents.scratchDir = lib.mkOption {
    type = lib.types.str;
    readOnly = true;
    default = "/data/agents";
    description = "Agent scratch root: parent of the per-session shell TMPDIRs and the launchers' TMPDIR, and home of topic dirs.";
  };

  config.flake.nixosModules.hosts-common =
    {
      config,
      pkgs,
      utils,
      ...
    }:
    let
      owner = metaOwner.username;
      ownerHome = config.users.users.${owner}.home;
      sweep = pkgs.writeShellApplication {
        name = "agents-scratch-sweep";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.jq
          pkgs.gnugrep
          pkgs.procps
        ];
        text = ''
          scratch=${lib.escapeShellArg scratchDir}
          sessions="$scratch/sessions"
          harness="${import ./_harness-tmp.nix "$scratch"}"

          # Sandboxed agents can replace these, and the globs below would follow a link.
          for dir in "$scratch" "$sessions" "$harness"; do
            if [ -L "$dir" ]; then
              echo "$dir is a symlink; nothing swept" >&2
              exit 1
            fi
          done

          trash="$scratch/.Trash-$(id -u)"
          echo "to restore a folder: rip --graveyard $trash -u <path>"
          failed=0
          live=" "
          for entry in ${lib.escapeShellArg "${ownerHome}/.claude/sessions"}/*.json; do
            if session="$(jq -er 'select(.pid and .sessionId) | "\(.pid) \(.sessionId)"' "$entry" 2>/dev/null)"; then
              [ ! -d "/proc/''${session%% *}" ] || live+="''${session#* } "
              continue
            fi
            # Claude names the file after its process. It is left over when that has
            # ended, or when a process that started after the last write has its ID.
            # Without any file, the glob names one that does not exist.
            age="$(ps -p "$(basename "$entry" .json)" -o etimes= 2>/dev/null)" || continue
            written="$(stat -c %Y -- "$entry" 2>/dev/null)" || continue
            [ $(($(date +%s) - written)) -le $((age + 60)) ] || continue
            echo "$entry does not name the running session; nothing swept" >&2
            exit 1
          done

          # Running Codex threads and Antigravity sessions hold an flock on their
          # lock file; compare device major:minor:inode against /proc/locks
          # without opening so a probe can neither steal nor recreate it.
          flockLive() {
            local lock maj min ino dev_ino
            for lock in "$@"; do
              IFS=: read -r maj min ino < <(stat -c '%Hd:%Ld:%i' -- "$lock" 2>/dev/null) || continue
              printf -v dev_ino '%02x:%02x:%s' "$maj" "$min" "$ino"
              if grep -Eq "^[0-9]+: FLOCK .* $dev_ino " /proc/locks; then
                return 0
              fi
            done
            return 1
          }

          # Returns 2 when find cannot read everything, since what it missed can
          # be recent.
          idleFor() {
            local recent unread=0
            recent="$(find "$1" -ignore_readdir_race -newermt "-$2 days" -print -quit)" || unread=2
            [ -z "$recent" ] || return 1
            return "$unread"
          }

          # trash-put copies what it cannot rename. If a folder is swapped for a link,
          # that would put private files where Codex can read them. A rename cannot
          # leave the scratch root, the only path the unit can write to.
          toTrash() (
            umask 077
            mkdir -p "$trash/files" "$trash/info" || exit 1
            # Moving a folder also writes to it. Copies from the Nix store are read-only.
            if [ -d "$1" ] && [ ! -L "$1" ] && [ ! -w "$1" ]; then
              chmod u+w -- "$1" || exit 1
            fi
            info="$(mktemp "$trash/info/''${1##*/}.XXXXXX.trashinfo")" || exit 1
            name="''${info##*/}"
            printf '[Trash Info]\nPath=%s\nDeletionDate=%s\n' \
              "$(jq -rn --arg path "$1" '$path | @uri | gsub("%2F"; "/")')" \
              "$(date +%Y-%m-%dT%H:%M:%S)" >"$info" || exit 1
            mv --no-copy -T -- "$1" "$trash/files/''${name%.trashinfo}" || {
              rm -- "$info"
              exit 1
            }
          )

          # A killed process leaves its socket file behind, so look for an open one.
          # Only names are compared, because a process can bind a relative path.
          socketOpen() {
            local names path
            names="$(find "$1" -ignore_readdir_race -type s -printf '/%f/\n' 2>/dev/null)" || true
            [ -n "$names" ] || return 1
            while read -r _ _ _ _ _ _ _ path; do
              [[ $names != *"/''${path##*/}/"* ]] || return 0
            done </proc/net/unix
            return 1
          }

          if [ -d "$sessions" ]; then
            for dir in "$sessions"/*/; do
              [ -d "$dir" ] || continue
              id="$(basename "$dir")"
              case "$live" in *" $id "*) continue ;; esac
              if flockLive \
                ${lib.escapeShellArg "${ownerHome}/.config/codex"}/thread-writer-locks/"$id".lock \
                ${lib.escapeShellArg "${ownerHome}/.config/orca/codex-accounts"}/*/home/thread-writer-locks/"$id".lock \
                ${lib.escapeShellArg "${ownerHome}/.gemini/antigravity"}/presence/"$id".lock \
                ${lib.escapeShellArg "${ownerHome}/.gemini/antigravity-cli"}/presence/"$id".lock \
                ${lib.escapeShellArg "${ownerHome}/.gemini/antigravity-ide"}/presence/"$id".lock; then
                continue
              fi
              idle=0
              idleFor "$dir" 7 || idle=$?
              if [ "$idle" = 0 ]; then
                echo "trashing idle session dir ''${dir%/}"
                toTrash "''${dir%/}" || {
                  echo "failed to trash ''${dir%/}" >&2
                  failed=1
                }
              elif [ "$idle" = 2 ]; then
                echo "keeping ''${dir%/}: cannot tell whether it is idle" >&2
                failed=1
              fi
            done
          fi

          # Most harness temp names carry no session ID, so nothing written since the
          # oldest running agent started counts as idle. These are kernel names, which
          # the nix wrappers of Claude, agy and the Hub change.
          harnessDays=7
          while read -r age; do
            if [ $((age / 86400 + 1)) -gt "$harnessDays" ]; then
              harnessDays=$((age / 86400 + 1))
            fi
          done < <(ps -C claude,.claude-wrapped,codex,agy,.agy-wrapped,antigravity-app -o etimes= || true)

          # claude-<uid> holds state shared by running sessions, so only its
          # per-session dirs and loose files expire.
          if [ -d "$harness" ]; then
            while IFS= read -r -d "" entry; do
              # A running agent may have deleted it since the listing.
              [ -e "$entry" ] || [ -L "$entry" ] || continue
              # Claude names its per-session dirs after the session, which a resumed
              # session may have written before its process started.
              case "$live" in *" ''${entry##*/} "*) continue ;; esac
              if socketOpen "$entry"; then continue; fi
              idle=0
              idleFor "$entry" "$harnessDays" || idle=$?
              if [ "$idle" = 0 ]; then
                echo "trashing idle harness temp $entry"
                toTrash "$entry" || {
                  echo "failed to trash $entry" >&2
                  failed=1
                }
              elif [ "$idle" = 2 ]; then
                echo "keeping $entry: cannot tell whether it is idle" >&2
                failed=1
              fi
            done < <(
              unread=0
              find "$harness" -ignore_readdir_race -mindepth 1 -maxdepth 1 ! \( -type d -name 'claude-[0-9]*' \) -print0 || unread=1
              for shared in "$harness"/claude-[0-9]*; do
                [ -d "$shared" ] && [ ! -L "$shared" ] || continue
                find "$shared" -ignore_readdir_race -mindepth 1 -maxdepth 1 -type f -print0 || unread=1
                find "$shared" -ignore_readdir_race -mindepth 2 -maxdepth 2 ! -path '*/bundled-skills/*' -print0 || unread=1
              done
              exit "$unread"
            )
            # What find could not list was not checked.
            wait "$!" || failed=1
          fi

          for dir in "$scratch"/*/; do
            case "$dir" in */sessions/) continue ;; esac
            idle=0
            idleFor "$dir" 60 || idle=$?
            case "$idle" in
              0) echo "topic dir idle for 60+ days: $dir" ;;
              2) echo "cannot tell whether this topic dir is idle: $dir" >&2 ;;
            esac
          done
          exit "$failed"
        '';
      };
      mountGate = mountGateFor scratchDir config.fileSystems utils;
    in
    {
      systemd = {
        # A mount-gated oneshot, not tmpfiles: /data is nofail, so tmpfiles would
        # create the directory on the root filesystem when the volume is absent.
        services.agents-scratch-dir = {
          description = "Provision the agent scratch directory";
          wantedBy = [ "multi-user.target" ];
          inherit (mountGate) unitConfig;
          # That unit gives a new volume to the owner.
          after = mountGate.after ++ [ "data-ownership.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            User = owner;
            Group = "users";
            ExecStart = [
              # Not as root: agents can replace the scratch root and what is inside
              # with a symlink, and install -d gives the target to the owner.
              (utils.escapeSystemdExecArgs [
                "${pkgs.coreutils}/bin/install"
                "-d"
                "-m"
                "0700"
                scratchDir
              ])
              (utils.escapeSystemdExecArgs [
                "${pkgs.coreutils}/bin/mkdir"
                "-p"
                harnessTmp
              ])
            ];
          };
        };

        # Session dirs and harness temp idle 7 days go to the trash. Except for the trash, nothing else in the scratch root expires; idle topic dirs only get logged.
        services.agents-scratch-sweep = {
          description = "Sweep idle agent session scratch";
          inherit (mountGate) after unitConfig;
          serviceConfig = {
            Type = "oneshot";
            User = owner;
            Group = "users";
            ExecStart = lib.getExe sweep;
            # The symlink checks run once, and a sandboxed agent could swap a folder
            # after them. A link must not lead to anything Codex cannot write itself.
            ProtectSystem = "strict";
            # "strict" leaves /home, /run/user and the two /dev folders writable.
            ProtectHome = "read-only";
            InaccessiblePaths = [
              "/dev/shm"
              "-/dev/mqueue"
            ];
            ReadWritePaths = [ "-${scratchDir}" ];
          };
        };
        timers.agents-scratch-sweep = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "daily";
            Persistent = true;
            RandomizedDelaySec = "1h";
          };
        };
      };
    };
}
