# Query Duplicati R2 snapshots

`duplicati-r2-list` answers questions about snapshots, paths, sizes and versions from a target's local database.
It downloads and decrypts nothing, and it can run during a backup.

It is installed on hosts where `services.duplicati-r2.stateDirReadableBy` names a user.
The users named there run it without `sudo`; for anyone else the database fails to open.

## Commands

`<slug>` is the target's key in the manifest.

```bash
# Snapshots, newest first: id, time, full-backup flag
duplicati-r2-list versions <slug>

# A directory in the latest snapshot, or in the one an id or a time selects
duplicati-r2-list ls <slug> /abs/path
duplicati-r2-list ls --snapshot 42 <slug> /abs/path
duplicati-r2-list ls --snapshot 2026-04-01T00:00:00Z <slug> /abs/path

# Size, hash and modification time of one file
duplicati-r2-list stat <slug> /abs/path/file.ext

# Every snapshot that has a path
duplicati-r2-list history <slug> /abs/path/file.ext

# Paths that match a glob or a regex; file contents are not searched
duplicati-r2-list grep <slug> '*.torrent'
duplicati-r2-list grep --regex <slug> '\.torrent$'
```

A time selects the newest snapshot at or before it.

## Global options

These go before the command:

- `--json` prints one JSON object per line; `stat` prints one indented object.
- `--db <path>` opens that database and skips the manifest.
- `--config <path>` reads another manifest than `/run/duplicati-r2/config.json`.

Without a readable manifest, the tool looks for the database at the two default places under `/var/lib/duplicati-r2`.
Pass `--db` or `--config` when the target keeps its state elsewhere.

## Exit codes

- `0`: success.
- `2`: an unknown option, a missing argument or a malformed value.
- `64`: an argument with a wrong value, an unknown target, or no snapshot at or before the given time.
- `65`: the database is damaged, or the schema version in its `Version` table is not one the tool knows.
- `66`: the manifest or database can't be read, the target is disabled, or the snapshot id or path does not exist.
