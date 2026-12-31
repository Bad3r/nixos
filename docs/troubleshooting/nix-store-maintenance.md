# Nix Store Maintenance

## Generation Thinning

`nh-clean.service` thins the system profile before running the general cleanup.
The thinner keeps the first and last generation in each recent 24-hour window.
It also keeps the newest generations, the selected generation and the newest generation matching the booted system.
For a booted specialisation, the thinner keeps its parent generation.

Preview the thinning decision on a host with automatic cleanup enabled.

```sh
nh-thin-generations --dry-run
```

Each scheduled run refreshes the boot menu from the selected system profile before garbage collection.
A failed refresh stops the service.
After correcting the bootloader error, run `sudo systemctl start nh-clean.service` to retry the refresh and continue cleanup.

`nh clean all` then applies its usual retention policy to every profile.
It can remove an older booted generation that the thinner kept when that generation falls outside the age and count limits.
Its boot menu entry can remain until the next refresh.

## Primary Workflow (`sss-nix-repair`)

Use the custom package command:

```sh
sss-nix-repair
```

What it does:

1. Runs `nh clean all --no-gc --keep-since 14d --keep 3`, refreshes the boot menu and runs `sudo nix store gc`
2. Runs `sudo nix-store --verify --check-contents --repair --option min-free 0`, which downloads or rebuilds damaged paths
3. Maps paths it could not repair to user/system generations
4. Lists all user/system generations
5. Prompts before deleting non-current corrupted generations
6. Refreshes the boot menu again after a repair or a deletion
7. Runs `sudo nix store gc` after a deletion, or when step 1 could not

Garbage is only collected after a successful boot menu refresh.

### Common Flags

```sh
sss-nix-repair --dry-run
sss-nix-repair --yes
sss-nix-repair --keep-since 30d --keep 5
sss-nix-repair --trust
sss-nix-repair --no-clean --no-verify
sss-nix-repair --help # or -h
```

`--trust` also reports paths without a trusted signature.
It never deletes generations for them.

## Manual Fallback Commands

If the helper command is unavailable, use:

```sh
nh clean all --no-gc --keep-since 14d --keep 3
sudo nix-store --verify --check-contents --repair --option min-free 0
sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot
sudo nix store gc
```

Run the last two again after deleting generations by hand, and skip the garbage collection if the refresh fails.

Nix does not report a failed rebuild.
Check every path reported as `was modified` or `disappeared` again, then find the generations that use a damaged path and handle them manually.
Only an answer that names the damage counts: `was modified`, `is not valid`, or `No such file or directory` for the path itself.
A disk error counts even when it names no path: `Input/output error`, `Structure needs cleaning` or `Bad message`.

After any other error, such as a broken connection to the Nix daemon, repeat the check.
`sss-nix-repair` lists such paths as `could not be checked`.
A path removed from the database has no roots; compare it with `readlink` of the profile links instead.
Nix reports such a path only once, so also run `nix-store --verify-path` on the `readlink` target of every generation link:

```sh
nix-store --verify-path /nix/store/<path>
nix-store -q --roots /nix/store/<path>
nix-env -p ~/.local/state/nix/profiles/profile --list-generations
sudo nix-env -p /nix/var/nix/profiles/system --list-generations
```
