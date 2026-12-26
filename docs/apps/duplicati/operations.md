# Duplicati R2 Operations

Everyday changes to the encrypted manifest and the backup units.
Commands run from the repository root, in the dev shell from `nix develop`.

- Restore a whole target: [restore.md](restore.md)
- Look up snapshots, paths and versions: [query.md](query.md)
- Get one file or a glob back: [extract.md](extract.md)
- Set or rotate a credential: [security.md](security.md#credential-rotation)

## Prerequisites

The service runs only on a host that passes the gates in `modules/hosts/common/duplicati.nix`.
A ready host with a missing encrypted file gets an evaluation warning that names both files.

`secrets/duplicati-r2.yaml` holds one key per credential under `duplicati-r2`.
A file with other key names needs `services.duplicati-r2.credentials.<NAME>.secret` in the host module.
Such a setting replaces the default list, so name every credential there.

`DUPLICATI_PASSPHRASE` is set once.
Changing it strands every existing backup.

## Manifest

`secrets/duplicati-config.json` is a SOPS binary-mode file whose whole content is the JSON manifest.
The fields are in [reference.md](reference.md).

Show it:

```bash
sops -d --input-type binary --output-type binary secrets/duplicati-config.json | jq
```

Create or replace it without writing the plaintext to disk.
`--filename-override` makes the `.sops.yaml` rule for the target path select the recipient:

```bash
sops -e --input-type binary --output-type binary \
  --filename-override secrets/duplicati-config.json \
  --output secrets/duplicati-config.json /dev/stdin <<'JSON'
{
  "bucket": "<bucket>",
  "targets": {
    "photos": {
      "path": "/srv/photos",
      "onCalendar": "daily",
      "extraArgs": ["--throttle-upload=5MB"]
    }
  },
  "verify": { "onCalendar": "weekly", "samples": 50 }
}
JSON
```

## Change a target

1. Set `filter` to a `jq` expression from the sections below, and apply it.
   A failed decryption or filter leaves the encrypted file as it was:

   ```bash
   manifest=$(sops -d --input-type binary --output-type binary \
     secrets/duplicati-config.json | jq -e "$filter") &&
     sops -e --input-type binary --output-type binary \
       --filename-override secrets/duplicati-config.json \
       --output secrets/duplicati-config.json /dev/stdin <<< "$manifest"
   ```

2. Check a new schedule:

   ```bash
   scripts/validate-oncalendar.sh 'Mon..Fri 02:00:00'
   ```

3. Commit and push the file [inside the `secrets` submodule](../../guides/host-onboarding-secrets.md), commit the new submodule revision here, and deploy.
   Activation rewrites the units and starts their timers.

4. Run the [post-deploy checks](#post-deploy-checks).

### Add a target

```bash
filter='.targets["<slug>"] = {
  path: "/abs/path",
  onCalendar: "daily",
  retention: "30D:1D"
}'
```

### Edit a target

Pick one of these, because each replaces the `filter` before it:

```bash
filter='.targets["<slug>"].onCalendar = "Mon..Fri 02:00:00"'
filter='.targets["<slug>"].path = "/new/abs/path"'
filter='.targets["<slug>"].extraArgs += ["--throttle-upload=10MB"]'
filter='del(.targets["<slug>"].retention)' # keep every version
```

### Disable a target

```bash
filter='.targets["<slug>"].enable = false'
```

The next activation removes the target's backup and verify units.
Its remote data and its manifest entry stay, and `enable = true` brings the units back.

## Manual operations

```bash
# Run a backup or a verification now
sudo systemctl start duplicati-r2-backup-<slug>.service
sudo systemctl start duplicati-r2-verify-<slug>.service

# Read the log of the last run
journalctl -xeu duplicati-r2-backup-<slug>.service

# Show the manifest that the units read
sudo jq . /run/duplicati-r2/config.json
```

A direct `duplicati-cli` call needs root, because `/etc/duplicati/r2.env` is only readable by root and the users in `stateDirReadableBy`.
Run it under the target's lock, as [recovery.md](recovery.md#verification) describes.

## Post-deploy checks

```bash
# The generator ended without an error
systemctl status duplicati-r2-generate-units.service

# Every enabled target has a timer
systemctl list-timers 'duplicati-r2-backup-*' 'duplicati-r2-verify-*'

# The databases are readable for the users in stateDirReadableBy
ls -la /var/lib/duplicati-r2/
```

`journalctl -u duplicati-r2-generate-units.service` names each target it skipped and why, such as a missing `onCalendar`.
