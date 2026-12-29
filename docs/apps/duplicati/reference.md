# Duplicati R2 Reference

Complete option surface, manifest schema, and runtime artifact catalog for `services.duplicati-r2`. Source of truth: `modules/services/duplicati-r2.nix`.

## services.duplicati-r2

| Option               | Type                     | Default                    | Notes                                                                                                                                                                                  |
| -------------------- | ------------------------ | -------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `enable`             | bool                     | `false`                    | Master toggle for the service.                                                                                                                                                         |
| `package`            | package                  | `pkgs.duplicati`           | Provides `duplicati-cli`.                                                                                                                                                              |
| `configFile`         | nullOr path              | `null`                     | Path to a SOPS-encrypted manifest. When set, the manifest is decrypted via a sops template into `/run/duplicati-r2/config.json`. When `null`, the manifest is rendered from `targets`. |
| `environmentFile`    | path                     | `/etc/duplicati/r2.env`    | Rendered dotenv with credentials, mode 0400. Path appears in the manifest so the helper scripts can locate it.                                                                         |
| `stateDir`           | path                     | `/var/lib/duplicati-r2`    | Root for per-target SQLite metadata. Created mode 0700 root:root.                                                                                                                      |
| `stateDirReadableBy` | listOf str               | `[]`                       | Users with [read access](security.md#state-directory-and-env-file-access).                                                                                                             |
| `bucket`             | str                      | see module default         | R2 bucket name. Used when the manifest does not override it. The literal default lives in the module source so docs do not duplicate the production identifier.                        |
| `hostname`           | nullOr str               | `null`                     | Override for the `<host>` segment in the destination URL. When `null`, falls back to `config.networking.hostName`.                                                                     |
| `credentials`        | attrsOf credentialModule | the `credentialNames` keys | Maps environment variable names to SOPS selectors.                                                                                                                                     |
| `targets`            | attrsOf targetModule     | `{}`                       | Inline target definitions. Required when `configFile` is `null`.                                                                                                                       |
| `verify`             | nullOr verifyModule      | `null`                     | Optional shared verification schedule applied to every target.                                                                                                                         |

## targetModule

| Option        | Type        | Default  | Notes                                                                                                                                                                |
| ------------- | ----------- | -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `enable`      | bool        | `true`   | When `false`, the generator skips the target. No backup or verify units are emitted. Existing remote data is untouched.                                              |
| `source`      | path        | required | Absolute directory to back up.                                                                                                                                       |
| `onCalendar`  | str         | required | systemd timer expression. Validate with `scripts/validate-oncalendar.sh`.                                                                                            |
| `stateDir`    | nullOr path | `null`   | Override the per-target SQLite directory. Defaults to `<stateDir>/<targetKey>`.                                                                                      |
| `retention`   | nullOr str  | `null`   | Duplicati retention rule. `null` keeps all versions. Strings containing `:` are passed as `--retention-policy=<value>`; bare durations become `--keep-time=<value>`. |
| `extraArgs`   | listOf str  | `[]`     | Additional flags appended to the `duplicati-cli` invocation.                                                                                                         |
| `destSubpath` | nullOr str  | `null`   | Override the bucket sub-prefix. Defaults to the target key (the attribute name).                                                                                     |

## verifyModule

| Option       | Type         | Default  | Notes                                                     |
| ------------ | ------------ | -------- | --------------------------------------------------------- |
| `onCalendar` | str          | required | systemd timer expression for the per-target verify timer. |
| `samples`    | positive int | `200`    | Number of random samples passed to `duplicati-cli test`.  |

## credentialModule

| Option   | Type | Default               | Notes                                                                                                       |
| -------- | ---- | --------------------- | ----------------------------------------------------------------------------------------------------------- |
| `secret` | str  | `duplicati-r2/<NAME>` | SOPS selector for the credential. Override per-key when the encrypted file uses non-default selector names. |

The default credential set covers the names in `credentialNames` inside `modules/services/duplicati-r2.nix`.
Each becomes a `sops.secrets."duplicati-r2/<NAME>"` entry sourced from `secrets/duplicati-r2.yaml`. The rendered env file concatenates them as `KEY=value` lines.

## Manifest schema

The decrypted manifest is plain JSON. Top-level keys:

```json
{
  "environmentFile": "/etc/duplicati/r2.env",
  "bucket": "<bucket>",
  "hostname": "<host>",
  "stateDir": "/var/lib/duplicati-r2",
  "targets": {
    "<target>": {
      "enable": true,
      "path": "/abs/path/on/host",
      "onCalendar": "Tue,Fri 03:00:00",
      "retention": "12M:1M",
      "extraArgs": ["--throttle-upload=5MB"],
      "stateDir": "/var/lib/duplicati-r2/<target>",
      "destSubpath": "<target>"
    }
  },
  "verify": {
    "onCalendar": "weekly",
    "samples": 200
  }
}
```

| Field                          | Required | Notes                                                                             |
| ------------------------------ | -------- | --------------------------------------------------------------------------------- |
| `environmentFile`              | no       | Falls back to `services.duplicati-r2.environmentFile`.                            |
| `bucket`                       | no       | Falls back to `services.duplicati-r2.bucket`.                                     |
| `hostname`                     | no       | Falls back to `services.duplicati-r2.hostname` then `config.networking.hostName`. |
| `stateDir`                     | no       | Falls back to `services.duplicati-r2.stateDir`.                                   |
| `targets.<target>.enable`      | no       | Default `true`. Setting `false` skips the target without removing it.             |
| `targets.<target>.path`        | yes      | Absolute source path.                                                             |
| `targets.<target>.onCalendar`  | yes      | Targets without `onCalendar` are skipped with a stderr warning.                   |
| `targets.<target>.retention`   | no       | Omit (or `null`) for keep-all behavior.                                           |
| `targets.<target>.extraArgs`   | no       | Defaults to `[]`.                                                                 |
| `targets.<target>.stateDir`    | no       | Per-target override.                                                              |
| `targets.<target>.destSubpath` | no       | Defaults to the key.                                                              |
| `verify`                       | no       | Omit to disable verification timers across all targets.                           |

## Generated runtime artifacts

| Path                                                     | Owner / mode   | Created by                                                                                            | Contents                                                                                                                                                        |
| -------------------------------------------------------- | -------------- | ----------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `/etc/duplicati/r2.env`                                  | root:root 0400 | sops template `duplicati-r2-env`                                                                      | `KEY=value` for every credential in `services.duplicati-r2.credentials`.                                                                                        |
| `/run/secrets/rendered/duplicati-r2-env-<user>`          | `<user>` 0400  | sops template per listed user                                                                         | [Copy](security.md#state-directory-and-env-file-access) of `r2.env`.                                                                                            |
| `/run/duplicati-r2/config.json`                          | root:root 0400 | sops template `duplicati-r2-manifest.json` (when `configFile` is set) or generator copy (inline mode) | Plaintext manifest used by every backup and verify run.                                                                                                         |
| `<stateDir>/duplicati-r2-<slug>.sqlite`                  | root:root 0600 | `duplicati-cli`                                                                                       | Per-target metadata DB (Block, BlocksetEntry, File, Fileset, Remotevolume, ...).                                                                                |
| `/run/duplicati-r2/locks/<slug>.lock`                    | directory 0700 | backup, verify, and the repair and restore scripts                                                    | Lock held while one of them uses the per-target metadata DB.                                                                                                    |
| `/run/systemd/system/duplicati-r2-backup-<slug>.service` | runtime        | generator                                                                                             | Oneshot calling `duplicati-r2-backup`.                                                                                                                          |
| `/run/systemd/system/duplicati-r2-backup-<slug>.timer`   | runtime        | generator                                                                                             | `OnCalendar=<schedule>`, `Persistent=true`.                                                                                                                     |
| `/run/systemd/system/duplicati-r2-verify-<slug>.service` | runtime        | generator (only when `verify` set)                                                                    | Oneshot calling `duplicati-r2-verify`.                                                                                                                          |
| `/run/systemd/system/duplicati-r2-verify-<slug>.timer`   | runtime        | generator (only when `verify` set)                                                                    | `OnCalendar=<verify.onCalendar>`, `Persistent=true`.                                                                                                            |
| `duplicati-r2-generate-units.service`                    | system unit    | module                                                                                                | Oneshot that rewrites all generated units. Triggered on activation and on changes to manifest, env file, or helper scripts (`restartTriggers`, `restartUnits`). |

## Slug normalization

Target attribute names are normalized into a slug used for unit names, the per-target SQLite filename and the lock:

- Characters outside `[A-Za-z0-9_-]` are replaced with `-`.
- Unit names also lose leading and trailing `-`, and an empty result becomes the literal string `target`.

A target `photos.old.` has the units `duplicati-r2-backup-photos-old.*` and the database `duplicati-r2-photos-old-.sqlite`.

Use only ASCII letters, digits, `.`, `_` and `-` in a target name, and don't start it with `-`.
The generated units do not quote it, so a name with a space is never backed up.

Slugs collide deterministically: `bank/data` and `bank-data` both normalize to `bank-data`. Pick attribute names that already match the normalized form to keep manifest, units, and SQLite filenames identical.

## Bucket layout

Every backup target writes under `s3://<bucket>/<hostname>/<destSubpath>/`.
The default `destSubpath` is the target key, so a manifest entry keyed `photos` on host `<host>` lands at `s3://<bucket>/<host>/photos/`.
Inside that prefix duplicati maintains its own object set (`*.dblock.zip.aes`, `*.dindex.zip.aes`, `*.dlist.zip.aes`).

## CLI tooling

`pkgs.duplicati-r2-tools` is an attrset of operator-facing CLIs that consume the per-target SQLite without touching R2. The service module auto-enables every member through `programs.duplicati-r2-tools.extended.enable` whenever `services.duplicati-r2.stateDirReadableBy` is non-empty.

| Attribute                         | Binary                 | Read scope                                                                                                                                                 | Cut |
| --------------------------------- | ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- | --- |
| `pkgs.duplicati-r2-tools.list`    | `duplicati-r2-list`    | Per-target SQLite at `<stateDir>/duplicati-r2-<slug>.sqlite`, opened `mode=ro` (concurrent reader; URI percent-encoded).                                   | A   |
| `pkgs.duplicati-r2-tools.extract` | `duplicati-r2-extract` | Per-target SQLite (`mode=ro`), R2 GETs (read-only) for the dblocks the requested file needs, AES decrypt in process memory, on-disk encrypted-block cache. | B   |

`duplicati-r2-list` accepts the target key as a positional argument, resolves `<stateDir>` via `/run/duplicati-r2/config.json` (overridable with `--config` or `--db`), and never opens an R2 connection or AES decryption path.
Operator workflow and full subcommand surface live in [`query.md`](query.md).
Design rationale: [`../../drafts/duplicati-r2-readonly-mount-investigation.md`](../../drafts/duplicati-r2-readonly-mount-investigation.md) Sections 3 (SQL schema) and 5.1 (Cut A scope).

`duplicati-r2-extract` resolves a single file (or a glob set) via the same SQLite resolver, fetches only the dblocks containing the file's content blocks from R2 (or a `file://` mirror), decrypts them through `pyAesCrypt`, and writes plaintext to a destination file, stdout, or an output directory. Plaintext never persists outside the operator-chosen sink. The workflow is in [`extract.md`](extract.md), and `--help` lists every flag. Design rationale: [`../../drafts/duplicati-r2-readonly-mount-investigation.md`](../../drafts/duplicati-r2-readonly-mount-investigation.md) Sections 4 (end-to-end design) and 5.2 (Cut B scope).

Cut C (read-only FUSE mount) is not implemented; the `pkgs.duplicati-r2-tools.mount` namespace is reserved for it.

## Operation pipeline

1. sops-nix decrypts `secrets/duplicati-r2.yaml` and (if `configFile` is set) `secrets/duplicati-config.json` during activation.
2. Templates render `/etc/duplicati/r2.env`, its per-user copies and `/run/duplicati-r2/config.json`. The first and the last set `restartUnits = [ "duplicati-r2-generate-units.service" ]`, so any change triggers regeneration.
3. `duplicati-r2-generate-units.service` runs once: cleans up old runtime units, parses the manifest, emits new backup and verify units for every enabled target with a valid `onCalendar`, then `systemctl daemon-reload`s and enables the timers with `--runtime`.
4. Timers fire on schedule, calling `duplicati-r2-backup` (or `duplicati-r2-verify`), which reads each `KEY=value` line of the env file without shell quoting, stops on a line of another form, and shells out to `duplicati-cli`. Blanks around a value are dropped, except in the passphrase. A passphrase of only blanks counts as missing.
5. `duplicati-cli` updates its per-target SQLite DB and uploads or verifies objects on R2.
