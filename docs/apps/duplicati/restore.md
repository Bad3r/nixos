# Restore a Duplicati R2 target

`scripts/duplicati/duplicati-r2-restore.sh` restores the files of one target whose paths match a regex.
Run it from the repository root, with `sudo`.
It reads the destination, the credentials and the local database from the runtime manifest, and it takes the target's lock.
`--help` lists every option and exit code.

One file or a small glob from a large archive comes back faster with [duplicati-r2-extract](extract.md).

## Restore files

1. Show how many files match and how much the restore downloads:

   ```bash
   sudo scripts/duplicati/duplicati-r2-restore.sh --dry-run <target> '.*\.pdf$'
   ```

2. Restore them to a directory on a disk, below one that only root or you can write to.
   `/tmp`, where files go without `--restore-path`, is in memory and suits small restores only:

   ```bash
   sudo scripts/duplicati/duplicati-r2-restore.sh \
     --restore-path /<disk>/restore <target> '.*\.pdf$'
   ```

3. Compare the restored files with the count from the dry run, which includes directories and symlinks.
   Copy the files into place.

4. Remove the restore directory.

The regex `.*` restores the whole target.
`--time` or `--version` selects an older snapshot, and `--chown` sets the owner of the restored files.

## Download size

A restore downloads every volume that holds at least one block of a matching file, and it downloads each volume whole.
The download is therefore often many times larger than the restored files.
In one measured case, 44 torrent files of about 10 MiB in total needed about 400 MiB from 8 volumes.

`--dry-run` prints the upper limit.

## Speed

The script sets the number of parallel downloads, decryptions and decompressions, because Duplicati's defaults follow the thread count of the host.
On a 12-thread host the defaults reached about 130 KiB/s from R2, while the workers sat idle.
A restore that uses R2 well reaches between 5,000 and 30,000 KiB/s.

Measure a running restore over five seconds:

```bash
pid=$(pgrep -nx Duplicati.Comma)
start=$(sudo awk '/^rchar:/ {print $2}' "/proc/$pid/io")
sleep 5
end=$(sudo awk '/^rchar:/ {print $2}' "/proc/$pid/io")
echo "$(((end - start) / 5 / 1024)) KiB/s"
```

`Duplicati.Comma` is the process name as the kernel shortens it.
`pgrep -f` would also match the shell that runs it.

A rate that stays below about 1,000 KiB/s means the downloads do not run in parallel.
The number of open connections says little, because one connection can carry many requests.

## Memory

Duplicati keeps the encrypted volumes it works on in memory, about eight at a time.
That is up to 1.6 GiB with volumes of 200 MiB.
Its volume cache comes on top and has no limit of its own.

Limit the cache on a host with little free memory:

```bash
sudo scripts/duplicati/duplicati-r2-restore.sh \
  --restore-path /<disk>/restore <target> '.*' -- \
  --restore-volume-cache-hint=2gb
```

A hint of `0` turns the cache off, and every block then downloads its volume again.
