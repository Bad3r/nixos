# Local mirrors

`git-mirror` keeps local clones of upstream repositories for offline reading and source lookups.
Every host on the common baseline turns it on in `modules/hosts/common/mirrors.nix`, which also holds the repository list.

- [Local mirror sync](local-mirrors-sync.md): what a sync does to a mirror, how local work survives it, and the maintenance run.
- [Local mirror docs](local-mirrors-docs.md): the Firefox source docs and Python documentation trees published beside their mirrors.
- [Local mirror troubleshooting](local-mirrors-troubleshooting.md): failed syncs and docs runs, by the line they log.

## Finding a mirror

`$LOCAL_MIRRORS` holds `localMirrors.root`, and `ls $LOCAL_MIRRORS` lists the mirrors a host carries.
Each repository spec lands in one flat directory under the root:

- GitHub shorthand `owner/repo` lands in `owner-repo`, so `NixOS/nixpkgs` is `$LOCAL_MIRRORS/NixOS-nixpkgs`.
- An HTTP(S) URL lands in its host and path joined by dashes, minus `.git`, a leading `www.`, and a `.com`, `.org`, or `.net` suffix.
  `https://codeberg.org/librewolf/settings.git` lands in `$LOCAL_MIRRORS/codeberg-librewolf-settings`.

## Reusing source

Check for a mirror before cloning or downloading upstream source.
Read upstream source without modifying tracked files, since [sync replaces tracked edits](local-mirrors-sync.md#local-work).
Untracked local files, including agent instructions, remain in place across syncs.
The mirror follows upstream; use the package's pinned revision when investigating installed behavior.

Read a file at that revision without checking out another branch:

```sh
git -C "$LOCAL_MIRRORS/ggml-org-llama.cpp" show <revision>:tools/server/README.md
```

For edits, make an independent local clone under the session's scratch directory:

```sh
git clone --no-hardlinks "$LOCAL_MIRRORS/ggml-org-llama.cpp" "$TMPDIR/llama.cpp"
git -C "$TMPDIR/llama.cpp" remote set-url origin https://github.com/ggml-org/llama.cpp.git
git -C "$TMPDIR/llama.cpp" switch --detach <revision>
```

If the revision is missing, fetch it from upstream into the scratch clone.
Fetch another upstream branch explicitly when the local clone lacks its refs.
Avoid `--shared` and object alternates: mirror maintenance can prune objects a dependent clone still needs.
Run builds and untrusted code in a disposable sandbox, following the agent's sandbox instructions.

## Adding a mirror

1. Add the spec to `programs.gitMirror.repos` in `modules/hosts/common/mirrors.nix`.
   A GitHub repository takes the `owner/repo` form even when its source is given as a GitHub URL.

2. Switch the host, from the repository root:

   ```sh
   ./build.sh --host <host>
   ```

3. Start a sync instead of waiting for the timer:

   ```sh
   systemctl --user start git-mirror.service
   ```

The sync logs `<spec>: cloned` in `journalctl --user -u git-mirror.service`, and the directory appears under `$LOCAL_MIRRORS`.
A mirror that only one host needs goes into `programs.gitMirror.repos` in that host's module, which merges with the common list.
Removing a spec stops its sync and leaves its directory in place until it is deleted by hand, and also the hidden `.partial-<directory>` of a clone that was interrupted.

## Mirror root

`modules/hosts/common/mirrors.nix` passes `localMirrors.root` to `programs.gitMirror.root`, so the provisioner and the sync share one path.
`local-mirrors-root.service`, defined in `modules/git/mirror-root.nix`, creates the root as a setgid directory with group `localMirrors.group`.
It then writes the `localMirrors.stampName` stamp into the root.
When a declared mount encloses the root, the unit starts after that mount and skips its run unless the mount is in place.

The sync and both docs services refuse to run without the stamp, so an unmounted volume never gets a stray root on `/`.
A root with no enclosing mount is created unconditionally at boot.
The `local-mirrors-enclosing-mount` flake check tests the enclosing-mount lookup, including roots without one.
