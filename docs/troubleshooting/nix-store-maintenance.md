# Nix Store Maintenance

This runbook defines the default repair workflow for each opted-in host.

## Host Defaults

Configured automation and store behavior:

- `modules/hosts/common/nh.nix`
  - `programs.nh.clean.enable = true`
  - `programs.nh.clean.dates = "daily"`
  - `programs.nh.clean.extraArgs = "--keep-since 14d --keep 3"`
  - `nh-thin-generations` runs before each clean
- `modules/hosts/songbird/hardware-config.nix`
  - `boot.loader.systemd-boot.configurationLimit = 6`
- `modules/base/nix-settings.nix`
  - `nix.settings.auto-optimise-store = true`

## Generation Thinning

`nh-thin-generations` runs as `ExecStartPre` of `nh-clean.service`. It keeps the
first and last system generation of each of the last three rolling 24 h
windows, the selected and booted generations, and the two newest generations.
It deletes every other system generation, so `nh clean` finds nothing left to
age out. After a deletion it runs `switch-to-configuration boot` from the
system profile, which rewrites the boot menu so no entry points at a deleted
system. A failed thinning run fails the unit and skips the clean and the store
GC.

Preview what the next run deletes:

```sh
nh-thin-generations --dry-run
```

`configurationLimit` caps the boot menu at the six newest remaining
generations; the booted generation can be kept without a menu entry.

Because `auto-optimise-store` is enabled globally, this workflow does not include a separate `nix store optimise` step.

## Primary Workflow (`sss-nix-repair`)

Use the custom package command:

```sh
sss-nix-repair
```

What it does:

1. Runs `nh clean all --keep-since 14d --keep 3`
2. Runs `sudo nix store verify --all --repair --no-trust`
3. Maps corrupted paths to user/system generations
4. Lists all user/system generations
5. Prompts before deleting non-current corrupted generations
6. Runs `sudo nix store gc` when deletions were performed

### Common Flags

```sh
sss-nix-repair --dry-run
sss-nix-repair --yes
sss-nix-repair --keep-since 30d --keep 5
sss-nix-repair --trust
sss-nix-repair --no-clean --no-verify
sss-nix-repair --help # or -h
```

## Manual Fallback Commands

If the helper command is unavailable, use:

```sh
nh clean all --keep-since 14d --keep 3
sudo nix store verify --all --repair --no-trust
```

Then inspect roots for any reported corrupted path and handle impacted generations manually:

```sh
nix-store -q --roots /nix/store/<path>
nix-env -p ~/.local/state/nix/profiles/profile --list-generations
sudo nix-env -p /nix/var/nix/profiles/system --list-generations
```
