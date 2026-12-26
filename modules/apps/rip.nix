/*
  Package: rip
  Description: Safe rm replacement that moves files to the trash.
  Repository: https://github.com/Bad3r/nixos

  Summary:
    * Moves files and directories to the FreeDesktop trash through trash-cli instead of deleting them.
    * Restores trashed files and lists the ones trashed from the current directory.

  Options:
    -u, --unbury [<path>...]: Restore trashed files, through a picker when no path is given.
    -s, --seance: List files trashed from the current directory.
    -i, --inspect: Show files and confirm before trashing them.
    --empty-trash: Permanently delete everything in the trash.
    --graveyard <path>: Use another trash directory.
    --one-file-system: Skip operands that hold a mount point.

  Notes:
    * `rm` is aliased to `rip`; the agent `rm` shim runs it with rm's own flags only.
    * An operand that is itself a mount point is skipped: trash-put cannot move it intact.
    * Trash entries on the home filesystem and in `extraTrash` expire ten days after they were trashed.
*/
{ config, ... }:
let
  mountGateFor =
    config.flake.lib.nixos._localMirrorsMountGate
      or (throw "modules/git/mirror-root.nix no longer exports flake.lib.nixos._localMirrorsMountGate");

  ripModule =
    {
      config,
      lib,
      metaOwner,
      pkgs,
      utils,
      ...
    }:
    let
      cfg = config.programs.rip.extended;
      owner = metaOwner.username;

      ripWrapper = pkgs.rip.override { trash-cli = cfg.package; };

      expireTrash = pkgs.writeShellApplication {
        name = "rip-expire-trash";
        runtimeInputs = [
          cfg.package
          pkgs.coreutils
          pkgs.findutils
        ];
        text = ''
          # The second argument is the directory that the service may change.
          trash_dir=$1
          # The home trash is normally a link to the store.
          if [[ -L $trash_dir ]]; then
            printf 'not emptying: %s is a link\n' "$trash_dir" >&2
            exit 0
          fi
          for dir in "$trash_dir/files" "$trash_dir/info"; do
            if [[ -L $dir ]]; then
              printf 'not emptying: %s is a link\n' "$dir" >&2
              exit 1
            fi
          done

          # trash-put moves a directory together with the mounts inside it, and
          # trash-empty would delete what is on them. mountinfo has resolved paths
          # with backslash, space, tab and newline as octal escapes.
          escape() {
            local path=$1
            path="''${path//\\/\\134}"
            path="''${path// /\\040}"
            path="''${path//$'\t'/\\011}"
            printf '%s\n' "''${path//$'\n'/\\012}"
          }
          enc="$(escape "$(realpath -m -- "$trash_dir")")"
          writable="$(escape "''${2-}")"
          writable_mounted=0
          while read -r _ _ _ _ mount_point _; do
            if [[ $mount_point == "$enc/files" || $mount_point == "$enc/files/"* ]]; then
              printf 'not emptying: %s is still mounted\n' "$mount_point" >&2
              exit 1
            fi
            [[ $mount_point != "$writable" ]] || writable_mounted=1
          done </proc/self/mountinfo

          # systemd mounts the one writable directory at its resolved path. With a
          # link in its place, the service could change another directory.
          if [[ $# -gt 1 && $writable_mounted == 0 ]]; then
            [[ -e $2 ]] || exit 0
            printf 'not emptying: %s is behind a link\n' "$2" >&2
            exit 1
          fi

          trash-empty -f --trash-dir "$trash_dir" 10

          # trash-empty exits 0 when it cannot delete an entry, and drops its
          # .trashinfo file all the same.
          [[ -d $trash_dir/files ]] || exit 0
          status=0
          while IFS= read -r -d "" entry; do
            if [[ ! -e $trash_dir/info/''${entry##*/}.trashinfo ]]; then
              printf 'left in the trash: %s\n' "$entry" >&2
              status=1
            fi
          done < <(find "$trash_dir/files" -mindepth 1 -maxdepth 1 -print0)
          exit "$status"
        '';
      };

      # Succeeds once ten days have passed since its first run.
      trashNotice = pkgs.writeShellApplication {
        name = "rip-trash-notice";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
        ];
        text = ''
          stamp=$1
          [[ -e $stamp ]] || touch "$stamp"
          [[ ! $(find "$stamp" -mtime +9) ]] || exit 0
          printf 'expired entries are kept until %s\n' "$(date -d "@$(($(date -r "$stamp" +%s) + 864000))")"
          exit 1
        '';
      };

      expiryService = trashDir: writableDir: {
        # A catch-up run at boot can come before the mount of a `nofail` volume.
        inherit (mountGateFor trashDir config.fileSystems utils) after unitConfig;
        # For newuidmap and newgidmap.
        path = [ "/run/wrappers" ];
        serviceConfig = {
          Type = "oneshot";
          User = owner;
          # The owner can replace a directory in the trash with a link, so the
          # service gets no capabilities. In a user namespace, as with
          # `podman unshare`, the owner can delete read-only directories and
          # files of rootless containers.
          ProtectSystem = "strict";
          # "strict" leaves these writable, so a link could lead there.
          InaccessiblePaths = [
            "/dev/shm"
            "-/dev/mqueue"
          ];
          # "strict" leaves /home writable. Hiding it also stops a link at the
          # writable path from leading there, which "read-only" does not.
          ProtectHome = if lib.hasPrefix "/home/" writableDir then "read-only" else true;
          ReadWritePaths = [ "-\"${writableDir}\"" ];
          PrivateTmp = true;
          ExecStart = lib.escapeShellArgs [
            (lib.getExe' pkgs.util-linux "unshare")
            "--map-root-user"
            "--map-auto"
            (lib.getExe cfg.expirePackage)
            trashDir
            writableDir
          ];
        };
      };

      ripCompletion = pkgs.writeTextFile {
        name = "rip-zsh-completion";
        destination = "/share/zsh/site-functions/_rip";
        text = ''
          #compdef rip

          # Hand-written completion for the rip wrapper; the flag list must stay
          # in sync with the case-statements in packages/rip.

          _rip_files() {
            # `(#m)` and `$MATCH` require extendedglob; ensure it is set even
            # when the caller's shell disables it. `localoptions` confines the
            # change to this function.
            setopt localoptions extendedglob
            # Mirror the escaping shim trash-cli uses in _trash_files (see
            # _trash-put / _trash-restore on the same fpath). Operate on a
            # copy of `words` because `line` only holds positional args while
            # `CURRENT` indexes `words`; mixing the two leaves the in-progress
            # word in the exclusion set and silently breaks completion when a
            # half-typed path contains a metachar.
            local -a tmp_words
            tmp_words=( "''${words[@]}" )
            tmp_words[CURRENT]=()
            tmp_words=( ''${tmp_words//(#m)[\[\]()\\*?#<>~\^\|]/\\$MATCH} )
            _files -F tmp_words
          }

          _rip() {
            local context state line curcontext="$curcontext"
            typeset -A opt_args

            # Exclusion lists mirror the wrapper's mode_count check: the four
            # mode flags (--empty-trash, -s/--seance, -u/--unbury, positional
            # FILES) are mutually exclusive. -i/--inspect is a trash-mode
            # modifier and is rejected by the wrapper alongside the mode
            # flags, so list it symmetrically. -u/--unbury also excludes the
            # global positional spec (`*`) so files-to-trash completion stops
            # firing once the operator has committed to a restore.
            _arguments -C -s -S \
              '(- *)'{-h,--help}'[print help and exit]' \
              '(--empty-trash --seance -s --unbury -u -i --inspect *)--empty-trash[permanently empty the trash]' \
              '(--empty-trash --seance -s --unbury -u -i --inspect *)'{-s,--seance}'[list files trashed from cwd]' \
              '(--empty-trash --seance -s --unbury -u -i --inspect *)'{-u,--unbury}'[restore trashed files (interactive picker if no PATH)]:*::path to restore:_rip_files' \
              '(--empty-trash --seance -s --unbury -u)'{-i,--inspect}'[inspect (ls -la) and prompt before trashing]' \
              {-f,--force}'[skip all confirmation prompts]' \
              {-v,--verbose}'[explain what is being moved to trash]' \
              '--graveyard=[override trash directory for this invocation]:trash dir:_files -/' \
              {-r,-R,-d,--recursive,--dir}'[rm compat, no-op]' \
              '--one-file-system[skip operands that hold a mount point]' \
              '*:files to trash:_rip_files'
          }

          _rip "$@"
        '';
      };
    in
    {
      options.programs.rip.extended = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether to enable the rip trash wrapper backed by trash-cli.";
        };

        package = lib.mkPackageOption pkgs "trash-cli" { };

        trashPath = lib.mkOption {
          type = lib.types.path;
          default = "/var/cache/Trash";
          description = ''
            Persistent trash store for files on the home filesystem. A
            symlink is created from `~/.local/share/Trash` to this path so
            `trash-cli` treats it as the FreeDesktop "home trash".

            This path must live on the same filesystem (same `st_dev`) as the
            files being trashed. `trash-cli` follows the FreeDesktop Trash
            spec and refuses to use the home trash for any file on a
            different volume, failing with "trash dir and file to be trashed
            are not in the same volume" and then falling back to per-volume
            `.Trash-<uid>` directories that an unprivileged user normally
            cannot create at a mount root. Pointing this at the `/tmp` tmpfs
            therefore breaks trashing every file under `/home` (a separate
            volume), which is why the default is a disk-backed path on the
            root filesystem rather than `/tmp/Trash`.

            The non-replacing `L` form is used for the symlink, so it is
            skipped if anything (real directory, file, or stale symlink with
            a different target) already exists at `~/.local/share/Trash`.
            Changing this option will not retarget an existing symlink:
            `unlink ~/.local/share/Trash`, then rebuild before trashing
            anything. `trash-cli` creates a real directory there when the
            symlink is missing, also after `rip` moved the symlink itself to
            the trash.

            `rip-expire-trash.timer` deletes entries daily, ten days after they
            were trashed. Files in the store without a `.trashinfo` record cannot
            be restored, and it deletes them at any age.
            `rip-expire-trash-<name>.timer` does the same for each directory in
            `extraTrash`, from ten days after its first run.
          '';
          example = "/home/alice/.cache/Trash";
        };

        extraTrash = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { config, ... }:
              {
                options = {
                  path = lib.mkOption {
                    type = lib.types.path;
                    description = "The trash directory.";
                  };
                  writablePath = lib.mkOption {
                    type = lib.types.path;
                    default = config.path;
                    defaultText = lib.literalExpression "config.path";
                    description = ''
                      Directory that the service may change. systemd follows a link
                      here, so where a sandboxed program can replace `path` itself,
                      set this to a parent directory that it cannot replace.
                    '';
                  };
                };
              }
            )
          );
          default = { };
          description = ''
            Other trash directories of the owner, whose entries also expire after
            ten days. `trash-cli` creates `.Trash-<uid>` at the root of each other
            volume. `home`, the trash of the home directory, is always included.
          '';
          example = {
            data.path = "/data/.Trash-1000";
          };
        };

        expirePackage = lib.mkOption {
          type = lib.types.package;
          internal = true;
          readOnly = true;
          default = expireTrash;
          description = "Script that deletes expired entries from the trash directory in its first argument.";
        };
      };

      config = lib.mkIf cfg.enable {
        # A real directory here is not the store.
        programs.rip.extended.extraTrash.home.path = "/home/${owner}/.local/share/Trash";

        environment.shellAliases.rm = "rip";

        environment.systemPackages = [
          cfg.package
          ripWrapper
          ripCompletion
        ];

        systemd = {
          # Bootstrap the trash store and point the XDG home trash at it. The
          # store sits on the same filesystem as the files being trashed (see
          # `trashPath` above), so it survives reboots outside the `/tmp` tmpfs.
          tmpfiles.settings."rip-trash" = {
            # No age: tmpfiles ages each nested file by its own timestamps, which
            # trashing a directory does not change, so it would empty a directory
            # of old files right after it was trashed.
            ${cfg.trashPath}.d = {
              mode = "0700";
              user = owner;
              group = "users";
            };
            # Bootstrap the XDG data parent so the symlink below can be placed
            # on freshly provisioned users. Without this, `L` is a no-op when
            # `~/.local/share` does not yet exist and `trash-cli` later
            # materialises `Trash` as a real directory.
            "/home/${owner}/.local/share".d = {
              mode = "0755";
              user = owner;
              group = "users";
            };
            # Point home-partition trash at the configured path. Use `L` (not
            # `L+`) so any existing entry at that path is preserved; users
            # migrating from another trash implementation must move it aside
            # before this symlink takes effect.
            "/home/${owner}/.local/share/Trash".L.argument = cfg.trashPath;
          };

          services = {
            rip-expire-trash = expiryService cfg.trashPath cfg.trashPath // {
              description = "Delete trash entries older than ten days";
            };
          }
          # One service each, so that a link in one trash directory reaches no other.
          // lib.mapAttrs' (
            name: trash:
            lib.nameValuePair "rip-expire-trash-${name}" (
              lib.recursiveUpdate (expiryService trash.path trash.writablePath) {
                description = "Delete entries older than ten days from ${trash.path}";
                serviceConfig = {
                  StateDirectory = "rip-expire-trash-${name}";
                  # The directory held entries before anything expired there, so
                  # nothing is deleted in the first ten days.
                  ExecCondition = "${lib.getExe trashNotice} %S/rip-expire-trash-${name}/first-run";
                };
              }
            )
          ) cfg.extraTrash;
          timers =
            lib.genAttrs
              ([ "rip-expire-trash" ] ++ map (name: "rip-expire-trash-${name}") (lib.attrNames cfg.extraTrash))
              (_: {
                wantedBy = [ "timers.target" ];
                timerConfig = {
                  OnCalendar = "daily";
                  Persistent = true;
                };
              });
        };
      };
    };
in
{
  flake.nixosModules.apps.rip = ripModule;
}
