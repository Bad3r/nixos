# Duplicati R2 Recovery

Failure modes, repair flow, and the impact-analysis playbook for missing or damaged remote volumes. Apply these procedures only after reducing the failure to a specific cause; blind `repair` runs are safe but slow.

## Failure modes

| Symptom (journal)                                                       | Meaning                                                                                                                                                                                                                                         | First response                                                                                                                                    |
| ----------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SourceIsMissing`                                                       | The source path declared in the manifest does not exist on the host.                                                                                                                                                                            | Confirm the source mount/path. If permanently gone, set `enable: false` on the target (see [operations.md](operations.md#disable-a-target)).      |
| `MissingRemoteFiles`                                                    | The local DB references one or more `*.dblock`/`*.dindex` objects that R2 does not have.                                                                                                                                                        | Run `repair` (see below). If repair cannot rebuild every missing volume, fall through to `list-broken-files` + `purge-broken-files`.              |
| HMAC-SHA256 verification failure                                        | A remote volume is truncated, mangled, or corrupted in transit. The AES Crypt wrapper is AES-256-CBC + HMAC-SHA256 (Encrypt-then-MAC); a damaged byte in the ciphertext flips the final HMAC.                                                   | Same as `MissingRemoteFiles`. Duplicati treats damaged volumes as missing because partial-block recovery is not supported.                        |
| `missing onCalendar` or `Failed to start systemd timer` (generator log) | The schedule string is absent, or invalid (systemd logs `Failed to parse calendar specification`).                                                                                                                                              | Validate with `scripts/validate-oncalendar.sh '<expr>'`, fix the manifest, redeploy.                                                              |
| `missing environment file ...`                                          | `/etc/duplicati/r2.env` was not produced.                                                                                                                                                                                                       | Confirm the credentials secret exists and `modules/hosts/common/imports.nix` still imports the SOPS runtime plus the optional Duplicati module.   |
| Generator exits non-zero                                                | Timer enable or start failed. For `collide on unit slug`, `contains a newline` or a trailing backslash, the generator refused the manifest and removed every backup and verify unit. A run that is still active keeps its service and finishes. | Inspect `journalctl -u duplicati-r2-generate-units.service`; the error line names the unit, target or field. Fix a refused manifest and redeploy. |

## Repair flow

`duplicati-cli repair <dest>` recreates missing `dlist` and `dindex` files from the local DB. Missing `dblock` files are rebuilt from local source only when `--rebuild-missing-dblock-files=true` is passed; without that flag, repair aborts with `MissingDblockFiles` instead of touching data files. Per-block hashes in the SQLite DB drive the rebuild: every block is identified by its hash (SHA-256 by default), so duplicati re-reads the recorded file offsets, re-hashes each blocksize chunk (1 MiB by default), and packs every chunk that still matches a missing block into a new dblock volume, uploaded with a fresh dindex.

A missing volume is fully replaced only when every constituent block can be located in still-present source data; only then does repair drop the old volume and its index files from the database. Blocks that cannot be recovered stay missing, and the files referencing them remain broken until `purge-broken-files` removes them from the snapshots.

```bash
sudo scripts/duplicati-r2-repair.sh --rebuild-missing-dblocks <target>
```

The script reads the destination, the credentials and the database path from the runtime manifest.
A direct `duplicati-cli repair` needs `--dbpath`, or it starts to recreate a database under root's config directory from R2.
If repair completes cleanly, the next scheduled backup proceeds normally.

## When repair cannot help

If the source is gone or only partially present, repair logs which volumes it could not rebuild and exits with the affected files still marked broken in the snapshot. The supported escape hatch lists the affected paths and then removes them from the snapshots:

```bash
sudo scripts/duplicati-r2-repair.sh --list-broken-files <target>
sudo scripts/duplicati-r2-repair.sh --purge-broken-files <target>
```

`purge-broken-files` does not delete remote volumes by itself; orphan dblocks become eligible for the next compact pass. After it succeeds, regular `restore` works for everything else without the missing-file error.

The remote archive remains usable. The damaged paths are simply removed from the snapshot manifest. There is no way to recover the bytes themselves once both the remote volumes and the source are gone.

## DB-driven impact analysis

When a `MissingRemoteFiles` error names specific volumes, the per-target SQLite database can map them back to the affected source paths without needing to run repair. This is the same procedure that identified the dblocks lost to the multipart-lifecycle sweep described in [security.md](security.md#bucket-lifecycle-caveat).

The database of a target is `duplicati-r2-<slug>.sqlite` in the target's `stateDir`, or in the top-level one when the manifest sets none for the target. For ad-hoc impact analysis (where there is no concurrent writer because backups are paused and none is still running, or the host is in recovery mode), open it with `immutable=1` to skip lock acquisition and WAL replay entirely:

> Note: this differs from `duplicati-r2-list` and `duplicati-r2-extract`, which use `mode=ro` only (no `immutable=1`) so they can read live state alongside an active duplicati instance. `immutable=1` is correct for forensic snapshots, not for the live DB.

```bash
dir=$(sudo jq -r '.targets["<target>"].stateDir // .stateDir // "/var/lib/duplicati-r2"' /run/duplicati-r2/config.json)
DB="file:$dir/duplicati-r2-<slug>.sqlite?mode=ro&immutable=1"

# Step 1. Find the Remotevolume IDs of the missing volumes.
sqlite3 -header "$DB" "
  SELECT ID, Name, Type, Size, State
  FROM Remotevolume
  WHERE State IN ('Uploading', 'Uploaded')
     OR Name IN ('<volume>.dblock.zip.aes', '<other>.dblock.zip.aes');
"
```

`State='Uploaded'` without a change to `Verified` is the sign of a multipart upload that started and never completed.
`Verified` rows match the objects on R2.

```bash
# Step 2. Map missing volumes to their affected source files.
sqlite3 -header "$DB" "
  WITH missing AS (
    SELECT ID FROM Remotevolume
    WHERE Name IN ('<volume>.dblock.zip.aes', '<other>.dblock.zip.aes')
  ),
  bad_blocks AS (
    SELECT ID FROM Block WHERE VolumeID IN (SELECT ID FROM missing)
  ),
  bad_blocksets AS (
    SELECT DISTINCT BlocksetID FROM BlocksetEntry WHERE BlockID IN (SELECT ID FROM bad_blocks)
  )
  SELECT
    f.Path,
    bs.Length AS file_size,
    (SELECT COUNT(*) FROM BlocksetEntry be WHERE be.BlocksetID = f.BlocksetID) AS total_blocks,
    (SELECT COUNT(*) FROM BlocksetEntry be
       WHERE be.BlocksetID = f.BlocksetID
         AND be.BlockID IN (SELECT ID FROM bad_blocks)) AS bad_blocks
  FROM File f
  JOIN Blockset bs ON bs.ID = f.BlocksetID
  WHERE f.BlocksetID IN (SELECT BlocksetID FROM bad_blocksets);
"
```

The output has one row per damaged version of a file, and `bad_blocks / total_blocks` is the part of that version that is lost.
Duplicati's `restore` refuses to write a damaged file, even when only one block is missing.
Use `purge-broken-files` to clean up the snapshot, then restore the rest.

## Verification

The manifest's `verify` field turns on verification timers for every backup target.
On each `verify.onCalendar` tick the unit runs `duplicati-cli test <dest> <n>` with the target's database.
Each sample downloads one random dlist, dindex and dblock, and checks their sizes and content hashes.

A run that finds damage exits with 3 or 100 and shows up in the journal.
A unit without a local database fails, because the hashes are recorded there.
A failed unit stays failed until the next tick, because a retry would pick other samples and could miss the damage.

Backups, verification and the repair and restore scripts take turns on the database through `/run/duplicati-r2/locks/<slug>.lock`.
Run a direct `duplicati-cli` call under `sudo flock /run/duplicati-r2/locks/<slug>.lock`.

A weekly run suits most archives.
A daily run finds a lost volume within a day, and a monthly one is enough for an archive that rarely changes.
At 200 samples, a few runs find corruption in 0.5% of the volumes with high probability.

## When the local DB is the problem

A database that is damaged, lost or out of step after a crash can be rebuilt from R2 alone.
Run these from the repository root.
The manifest and the repair script know a target by its key, and the unit, lock and file names use its [slug](reference.md#slug-normalization).
For most targets all three values below are the same, but the slug of `archive.2026` is `archive-2026`, and unit names also lose a `-` at either end:

```bash
target=<target>
slug=<slug>
unit=<slug in unit names>
dir=$(sudo jq -r --arg target "$target" \
  '.targets[$target].stateDir // .stateDir // "/var/lib/duplicati-r2"' /run/duplicati-r2/config.json)

# Keep the units from running without a database
sudo systemctl stop duplicati-r2-{backup,verify}-"$unit".{timer,service}

# Keep a damaged database and its journal files for a later look; skip this if they are gone
kept="$dir/damaged-$slug-$(date -u +%Y%m%d-%H%M%S)"
sudo mkdir "$kept"
sudo flock "/run/duplicati-r2/locks/$slug.lock" \
  find "$dir" -maxdepth 1 -name "duplicati-r2-$slug.sqlite*" -exec mv -t "$kept" {} +

sudo scripts/duplicati-r2-repair.sh "$target" &&
  sudo systemctl start duplicati-r2-{backup,verify}-"$unit".timer
```

If the repair fails, the timers stay stopped until the next reboot or deploy.
Run the whole block again before that: it moves the partial database aside, and a backup must not start on it.
Without verification in the manifest, `systemctl` reports that the verify units do not exist.
Users in `stateDirReadableBy` can read the new database after the next backup.

A repair without a database downloads every dlist and dindex file of the archive, which makes it the slowest way to recover.

## Single-file recovery from R2

`duplicati-r2-extract` gets one file or a glob back without a full restore: [extract.md](extract.md).
