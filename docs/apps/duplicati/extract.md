# Extract files from Duplicati R2

`duplicati-r2-extract` gets one file, or the files that match a glob, out of a snapshot.
It downloads only the volumes that hold their blocks and decrypts them in memory.

Use it when the archive is too large to restore on the host, or when only a few files are needed.
[restore.md](restore.md) covers larger restores.

## Commands

```bash
# One file from the latest snapshot
duplicati-r2-extract <slug> /abs/path/file --output /tmp/recovered

# One file to stdout
duplicati-r2-extract <slug> /abs/path/file --output - | head -200

# Every match of a glob, with its directories, under one directory
duplicati-r2-extract <slug> --include '*.torrent' --output-dir /tmp/torrents

# From another snapshot, by id or time
duplicati-r2-extract <slug> /abs/path/file --output /tmp/out --snapshot 42

# From a local copy of the target's volumes
duplicati-r2-extract <slug> /abs/path/file --output /tmp/out --source file:///mnt/r2-mirror
```

`--json` adds a summary on stderr with the restored bytes, the fetched volumes and the downloaded bytes.
`--db` and `--config` select the database as in [query.md](query.md#global-options).
With `--db`, the manifest still decides where the volumes come from.
`--help` lists every option.

### Globs

- A pattern without `/` matches the file name at any depth.
- A pattern with `/` matches the full path: `/data/*.bin` finds direct children, `/data/**/*.bin` finds all below.
- A missing leading `/` is added.

## Source

The tool reads the object prefix that the backup units write to.

- Host: `DUPLICATI_R2_HOST`, then the manifest's `hostname`, then the short host name.
- Target: the manifest's `destSubpath`, then the slug.
- Bucket: the manifest's `bucket`, then `R2_BUCKET`, then the module's default.
- Endpoint: the order in the [operating invariants](README.md#operating-invariants).

A user who can't read the manifest gets the fallbacks.
Set `DUPLICATI_R2_HOST` when the manifest names another host than the machine's own.

`--source file://` skips all of this and reads the volumes directly from that directory.

## Credentials

The R2 keys and the passphrase come from the user's own copy of the credentials file, else from `/etc/duplicati/r2.env`.
`--env-file` names another file.
Users in `services.duplicati-r2.stateDirReadableBy` have a copy; [security.md](security.md#state-directory-and-env-file-access) describes that access.

`--env-file` refuses a symlink, so pass the real path of a linked file.
`--passphrase-env <VAR>` takes the passphrase from an environment variable.
With `--source file://` the credentials file is then not needed.

## Files it writes

The restored file gets its name only when it is complete.
Until then it is a `.duplicati-*.partial` file in the same directory, and an error or an interrupt removes it.
A kill with SIGKILL or a power cut can leave one behind.
It holds decrypted content, so look for it afterwards:

```bash
find /tmp/torrents -name '.duplicati-*.partial'
```

Downloaded volumes stay encrypted in a cache under `$XDG_CACHE_HOME/duplicati-r2-tools`, or `~/.cache/duplicati-r2-tools`.
Each target has its own cache there.
The oldest volumes go first when a target's cache reaches `--cache-size`, and `--cache-size 0` turns it off.
Drop the cache at any time:

```bash
rip "${XDG_CACHE_HOME:-$HOME/.cache}/duplicati-r2-tools"
```

## Exit codes

- `0`: success.
- `2`: an unknown option, a missing target or a malformed value.
- `64`: arguments that don't fit together, an unknown target, or no passphrase.
  A time before the first snapshot and a snapshot path with `..` in glob mode give it too.
- `65`: damaged data, a wrong passphrase, or an unknown database schema.
- `66`: a file, a volume, the path in the snapshot or the credentials can't be read.

Every volume's checksum is tested before its data is used.
A damaged volume ends the run with its name, and nothing is filled in for it.
