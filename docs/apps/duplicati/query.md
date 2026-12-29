# Query Duplicati R2 snapshots

`duplicati-r2-list` answers questions about snapshots, paths, sizes and versions from a target's local database.
It downloads and decrypts nothing, and it can run during a backup.

It is installed on hosts where `services.duplicati-r2.stateDirReadableBy` names a user.
The users named there run it without `sudo`; for anyone else the database fails to open.

Those users can read the state directory but not write to it, and SQLite may need to create a file there.
The tool then reads a copy in `$TMPDIR` that only the user can open, and deletes it as soon as it is open.
The copy needs as much free space as the database, and the space is freed when the tool ends.
A SIGKILL or a power cut during the copy can leave a `duplicati-r2-*` directory in `$TMPDIR`.

## Commands

`<target>` is the target's key in the manifest.

```bash
# Snapshots, newest first: id, time, full-backup flag
duplicati-r2-list versions <target>

# A directory in the latest snapshot, or in the one an id or a time selects
duplicati-r2-list ls <target> /abs/path
duplicati-r2-list ls --snapshot 42 <target> /abs/path
duplicati-r2-list ls --snapshot 2026-04-01T00:00:00Z <target> /abs/path

# Size, hash and modification time of one file
duplicati-r2-list stat <target> /abs/path/file.ext

# Every snapshot that has a path
duplicati-r2-list history <target> /abs/path/file.ext

# Paths that match a glob or a regex; file contents are not searched
duplicati-r2-list grep <target> '*.torrent'
duplicati-r2-list grep --regex <target> '\.torrent$'
```

A time selects the newest snapshot at or before it.

## Another database or manifest

`--db` and `--config` open another database or manifest; like `--json`, they go before the command.
Without a readable manifest, the tool looks for the database at the two default places under `/var/lib/duplicati-r2`.
Pass one of the two options when the target keeps its state elsewhere.

The tool stops when the schema version in the database's `Version` table is not one it knows.
A Duplicati update can cause that.
