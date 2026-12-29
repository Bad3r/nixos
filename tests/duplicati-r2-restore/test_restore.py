# Copyright (c) 2026 Bad3r
# ruff: noqa: PT009 -- the suite uses the standard-library unittest runner.

"""Exercise the restore wrapper with generated manifests, SQLite files and a recording CLI."""

import fcntl
import json
import locale
import os
import shutil
import signal
import sqlite3
import subprocess
import tempfile
import threading
import unittest
from contextlib import closing
from pathlib import Path
from typing import TypedDict

SUBJECT = Path(__file__).resolve().parents[2] / "scripts/duplicati/duplicati-r2-restore.sh"


class _Call(TypedDict):
    endpoint: str
    argv: list[str]
    passphrase: str
    region: str
    custom: str


class RestoreTests(unittest.TestCase):
    """Run the wrapper as the current user with a private destination and environment."""

    def setUp(self) -> None:
        """Isolate every path used by the wrapper and its subprocesses."""
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.state = self.root / "state"
        self.state.mkdir()
        self.config = self.root / "config.json"
        self.settings = self.root / "fixture.env"
        self.calls = self.root / "calls.jsonl"
        self.destination = self.root / "output"
        self._write_settings("R2_S3_ENDPOINT=fixture.invalid")
        self._write_target({})
        bindir = self.root / "bin"
        bindir.mkdir()
        cli = bindir / "duplicati-cli"
        cli.write_text(
            f"#!{shutil.which('bash')}\n"
            """jq -cn --arg endpoint "$AWS_ENDPOINT_URL" """
            """--arg passphrase "${PASSPHRASE:-}" """
            """--arg region "${AWS_REGION:-}" """
            """--arg custom "${CUSTOM_TEST_VAR:-}" --args """
            """'{endpoint: $endpoint, argv: $ARGS.positional, passphrase: $passphrase, """
            """region: $region, custom: $custom}' -- "$@" >>"$CALLS"\n"""
        )
        cli.chmod(0o700)
        self.env = {
            "PATH": f"{bindir}:{os.environ['PATH']}",
            "HOME": str(self.root),
            "TMPDIR": str(self.root),
            "CALLS": str(self.calls),
            "DUPLICATI_R2_CONFIG": str(self.config),
            "DUPLICATI_R2_LOCK_DIR": str(self.root / "locks"),
        }
        # As in the repair suite, substitute only the root check in a private copy.
        guard = "if [[ ${EUID:-$(id -u)} -ne 0 ]]; then"
        source = SUBJECT.read_text()
        self.assertEqual(source.splitlines().count(guard), 1)
        self.subject = self.root / "restore.sh"
        self.subject.write_text(source.replace(guard + "\n", "if false; then\n"))

    def _write_settings(self, *endpoints: str) -> None:
        self.settings.write_text(
            "AWS_ACCESS_KEY_ID=fixture\nAWS_SECRET_ACCESS_KEY=fixture\n"
            "DUPLICATI_PASSPHRASE=fixture\n" + "\n".join(endpoints) + "\n"
        )

    def _write_target(self, target: dict[str, object]) -> None:
        self.config.write_text(
            json.dumps(
                {
                    "hostname": "test-host",
                    "bucket": "test-bucket",
                    "stateDir": str(self.state),
                    "environmentFile": str(self.settings),
                    "targets": {"photos": target},
                }
            )
        )

    def _restore(self, *options: str, expected: int = 0) -> str:
        result = subprocess.run(
            [
                "bash",
                self.subject,
                "--restore-path",
                self.destination,
                "--chown",
                "none",
                *options,
                "photos",
                ".*",
            ],
            env=self.env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, expected, result.stderr + result.stdout)
        return result.stdout if expected == 0 else result.stderr

    def _last_call(self) -> _Call:
        return json.loads(self.calls.read_text().splitlines()[-1])

    def test_disabled(self) -> None:
        """Explicit false blocks the restore before it touches the destination."""
        self._write_target({"enable": False})
        output = self._restore(expected=66)
        self.assertIn("target 'photos' is disabled", output)
        self.assertIn("Do not enable the deployed target first", output)
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.destination.exists())
        enabled_targets: list[dict[str, object]] = [{}, {"enable": None}, {"enable": True}]
        for target in enabled_targets:
            self._write_target(target)
            self._restore()
            self.assertEqual(self._last_call()["argv"][0], "restore")
            self.calls.unlink()

    def test_account_endpoint(self) -> None:
        """Restores read from the host that the backup units write to."""
        account = "R2_ACCOUNT_ID=test-account"
        account_host = "test-account.r2.cloudflarestorage.com"
        aws = "AWS_ENDPOINT_URL=https://aws.invalid"
        url = "R2_S3_ENDPOINT_URL=https://url.invalid"
        for endpoint, host, sdk_host in (
            ([account], account_host, account_host),
            ([account, aws], account_host, account_host),
            ([account, "R2_S3_ENDPOINT=host.invalid"], "host.invalid", "host.invalid"),
            ([account, url], account_host, "url.invalid"),
            ([url], "url.invalid", "url.invalid"),
            ([aws], "aws.invalid", "aws.invalid"),
        ):
            with self.subTest(endpoint=endpoint):
                self._write_settings(*endpoint)
                self._restore()
                call = self._last_call()
                self.assertEqual(call["endpoint"], f"https://{sdk_host}")
                self.assertIn(f"&s3-server-name={host}&", call["argv"][1])
                self.calls.unlink()

    def test_empty_subpath(self) -> None:
        """An empty subpath means the slug, as in the backup units."""
        self._write_target({"destSubpath": ""})
        self._restore()
        self.assertIn("test-host/photos?", self._last_call()["argv"][1])

    def test_multiline_argument(self) -> None:
        """Embedded and trailing newlines belong to the same CLI argument."""
        label = "--label=one\ntwo\n"
        self._write_target({"extraArgs": ["--first", "", label, "--last"]})
        self._restore()
        self.assertEqual(self._last_call()["argv"][-3:], ["--first", label, "--last"])

    def test_invalid_argument(self) -> None:
        """An unrepresentable argument must not run a restore with a partial argv."""
        for invalid in (["--valid", "a\0b"], ["--valid", 1], {"name": "value"}):
            with self.subTest(invalid=invalid):
                self._write_target({"extraArgs": invalid})
                self.assertIn("invalid extraArgs", self._restore(expected=78))
                self.assertFalse(self.calls.exists())

    @property
    def _db_path(self) -> Path:
        return self.state / "duplicati-r2-photos.sqlite"

    @staticmethod
    def _create_database(db: sqlite3.Connection) -> None:
        db.executescript(
            """
            CREATE TABLE Fileset (ID INTEGER PRIMARY KEY, Timestamp INTEGER);
            CREATE TABLE File (
                ID INTEGER PRIMARY KEY, Path TEXT, BlocksetID INTEGER, MetadataID INTEGER
            );
            CREATE TABLE Metadataset (ID INTEGER PRIMARY KEY, BlocksetID INTEGER);
            CREATE TABLE FilesetEntry (FilesetID INTEGER, FileID INTEGER);
            CREATE TABLE Blockset (ID INTEGER PRIMARY KEY, Length INTEGER);
            CREATE TABLE BlocksetEntry (BlocksetID INTEGER, BlockID INTEGER);
            CREATE TABLE Block (ID INTEGER PRIMARY KEY, VolumeID INTEGER);
            CREATE TABLE Remotevolume (ID INTEGER PRIMARY KEY, Name TEXT, Size INTEGER, State TEXT);
            INSERT INTO Fileset VALUES (1, 100);
            INSERT INTO File VALUES (1, '/old', 1, 1);
            INSERT INTO FilesetEntry VALUES (1, 1);
            INSERT INTO Blockset VALUES (1, 7);
            INSERT INTO BlocksetEntry VALUES (1, 1);
            INSERT INTO Block VALUES (1, 1);
            INSERT INTO Remotevolume VALUES (1, 'old-block', 19, 'Verified');
            """
        )

    def _assert_impact(self, output: str, fileset: int, plain: int, encrypted: int) -> None:
        timestamp = {1: "1970-01-01 00:01:40", 2: "1970-01-01 00:03:20"}[fileset]
        self.assertIn(f"Fileset        : ID={fileset} ({timestamp} UTC)\n", output)
        self.assertIn("Files matched  : 1\n", output)
        self.assertIn(f"Plaintext bytes: {plain} (", output)
        self.assertIn("Unique dblocks : 1\n", output)
        self.assertIn(f"Fetch ceiling  : {encrypted} (", output)
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.destination.exists())

    def test_apostrophe(self) -> None:
        """A literal apostrophe in stateDir survives the full impact query."""
        self.state = self.root / "owner's state"
        self.state.mkdir()
        self._write_target({})
        with closing(sqlite3.connect(self._db_path)) as db:
            self._create_database(db)
        before = self._db_path.read_bytes()
        self._assert_impact(self._restore("--dry-run"), 1, 7, 19)
        self.assertEqual(self._db_path.read_bytes(), before)

    def test_metadata_volumes(self) -> None:
        """The ceiling covers metadata in its own volume, also for a folder without contents."""
        with closing(sqlite3.connect(self._db_path)) as db:
            self._create_database(db)
            db.executescript(
                """
                INSERT INTO Metadataset VALUES (1, 2);
                INSERT INTO Blockset VALUES (2, 5);
                INSERT INTO BlocksetEntry VALUES (2, 2);
                INSERT INTO Block VALUES (2, 2);
                INSERT INTO Remotevolume VALUES (2, 'metadata', 23, 'Verified');
                """
            )
            output = self._restore("--dry-run")
            self.assertIn("Plaintext bytes: 7 (", output)
            self.assertIn("Unique dblocks : 2\n", output)
            self.assertIn("Fetch ceiling  : 42 (", output)
            db.execute("UPDATE File SET Path = '/old/', BlocksetID = -100")
            db.commit()
        output = self._restore("--dry-run")
        self.assertIn("Unique dblocks : 1\n", output)
        self.assertIn("Fetch ceiling  : 23 (", output)

    def test_wal(self) -> None:
        """All dry-run stages see the committed snapshot while the writer holds the WAL."""
        with closing(sqlite3.connect(self._db_path)) as writer:
            self.assertEqual(writer.execute("PRAGMA journal_mode=WAL").fetchone(), ("wal",))
            self._create_database(writer)
            self.assertEqual(
                writer.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone(), (0, 0, 0)
            )
            before = self._db_path.read_bytes()
            writer.executescript(
                """
                BEGIN;
                INSERT INTO Fileset VALUES (2, 200);
                INSERT INTO File VALUES (2, '/new', 2, 1);
                INSERT INTO FilesetEntry VALUES (2, 2);
                INSERT INTO Blockset VALUES (2, 32);
                INSERT INTO BlocksetEntry VALUES (2, 2);
                INSERT INTO Block VALUES (2, 2);
                INSERT INTO Remotevolume VALUES (2, 'new-block', 57, 'Verified');
                COMMIT;
                BEGIN;
                INSERT INTO Fileset VALUES (3, 300);
                """
            )
            wal = Path(f"{self._db_path}-wal")
            committed = wal.read_bytes()
            self.assertTrue(committed)
            self.assertEqual(self._db_path.read_bytes(), before)
            self._assert_impact(self._restore("--dry-run"), 2, 32, 57)
            self._assert_impact(self._restore("--dry-run", "--version", "1"), 1, 7, 19)
            self._assert_impact(self._restore("--dry-run", "--time", "@200"), 2, 32, 57)
            self.assertEqual(self._db_path.read_bytes(), before)
            self.assertEqual(wal.read_bytes(), committed)

    def test_dry_run_waits(self) -> None:
        """A dry run reads the database only once a backup has released the target."""
        with closing(sqlite3.connect(self._db_path)) as db:
            self._create_database(db)
        locks = self.root / "locks"
        locks.mkdir()
        with (locks / "photos.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            command = ["bash", self.subject, "--dry-run", "photos", ".*"]
            with subprocess.Popen(
                command,
                env=self.env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                start_new_session=True,
            ) as process:
                assert process.stderr is not None  # noqa: S101
                # Without this, a failure below would leave the script and its flock waiting.
                watchdog = threading.Timer(30, os.killpg, (process.pid, signal.SIGKILL))
                watchdog.start()
                try:
                    self.assertIn("Waiting for another operation", process.stderr.readline())
                    with closing(sqlite3.connect(self._db_path)) as db:
                        db.execute("UPDATE Fileset SET Timestamp = 200")
                        db.execute("INSERT INTO Fileset VALUES (2, 100)")
                        db.commit()
                    fcntl.flock(lock, fcntl.LOCK_UN)
                    output, _ = process.communicate()
                except BaseException:
                    os.killpg(process.pid, signal.SIGKILL)
                    raise
                finally:
                    watchdog.cancel()
        self.assertEqual(process.returncode, 0)
        self.assertIn("Fileset        : ID=1 (1970-01-01 00:03:20 UTC)", output)

    def test_env_file_parsed_literally(self) -> None:
        """Env values are parsed without shell expansion, quote stripping, or dropped exports."""
        marker = self.root / "pwned"
        literal_pw = f"a$UNBOUND\\b'c;touch {marker} $(exit 9)"
        self.settings.write_text(
            "AWS_ACCESS_KEY_ID=fixture\n"
            "AWS_SECRET_ACCESS_KEY=fixture\n"
            "R2_ACCOUNT_ID=test-account\n"
            f"DUPLICATI_PASSPHRASE={literal_pw}\n"
        )
        self._restore()
        self.assertFalse(marker.exists())
        self.assertEqual(self._last_call()["passphrase"], literal_pw)

        for quoted_pw in ('"my"pass"', "'wrapped'", '""', "  blanks  "):
            self.settings.write_text(
                "AWS_ACCESS_KEY_ID=fixture\n"
                "AWS_SECRET_ACCESS_KEY=fixture\n"
                "R2_ACCOUNT_ID=test-account\n"
                f"DUPLICATI_PASSPHRASE={quoted_pw}\n"
            )
            self._restore()
            self.assertEqual(self._last_call()["passphrase"], quoted_pw)

        self.settings.write_text(
            "AWS_ACCESS_KEY_ID=fixture\n"
            "AWS_SECRET_ACCESS_KEY=fixture\n"
            "R2_ACCOUNT_ID=test-account\n"
            "DUPLICATI_PASSPHRASE=fixture\n"
            "export AWS_REGION=  weur  \n"
            "export CUSTOM_TEST_VAR=hello\n"
        )
        self._restore()
        call = self._last_call()
        self.assertEqual(call["region"], "weur")
        self.assertEqual(call["custom"], "hello")

        self.calls.unlink(missing_ok=True)
        self.settings.write_text(self.settings.read_text() + "not a dotenv assignment\n")
        err = self._restore(expected=78)
        self.assertIn("malformed line in environment file", err)
        self.assertFalse(self.calls.exists())

    def test_blank_passphrase_refused(self) -> None:
        """A passphrase of only blanks counts as missing."""
        for blank_pw in ("", "   ", " \t "):
            self.settings.write_text(
                "AWS_ACCESS_KEY_ID=fixture\n"
                "AWS_SECRET_ACCESS_KEY=fixture\n"
                "R2_ACCOUNT_ID=test-account\n"
                f"DUPLICATI_PASSPHRASE={blank_pw}\n"
            )
            err = self._restore(expected=78)
            self.assertIn("DUPLICATI_PASSPHRASE missing", err)
            self.assertFalse(self.calls.exists())

    def test_env_file_rejects_non_ascii_key_in_utf8_locale(self) -> None:
        """Non-ASCII keys and Unicode whitespace are rejected as malformed under en_US.UTF-8."""
        prev = locale.setlocale(locale.LC_ALL)
        try:
            locale.setlocale(locale.LC_ALL, "en_US.UTF-8")
        except locale.Error:
            self.skipTest("en_US.UTF-8 locale unavailable")
        finally:
            locale.setlocale(locale.LC_ALL, prev)

        orig_env = self.env
        self.env = {**orig_env, "LC_ALL": "en_US.UTF-8"}
        try:
            for bad_line in (
                "café=val",
                "export café=val",
                "\u2000# comment",
                "\u2000FOO=bar",
                "export\u2000FOO=bar",
            ):
                self.calls.unlink(missing_ok=True)
                self._write_settings("R2_ACCOUNT_ID=test-account", bad_line)
                err = self._restore(expected=78)
                self.assertIn("malformed line in environment file", err)
                self.assertFalse(self.calls.exists())
        finally:
            self.env = orig_env

    def test_url_endpoint_path_stripped(self) -> None:
        """URL-only endpoints extract the host safely and reject invalid URLs."""
        for line, expected_host, expected_endpoint in (
            ("R2_S3_ENDPOINT_URL=https://url.example/sub/path", "url.example", None),
            ("R2_S3_ENDPOINT_URL=HTTPS://url.example/sub/path", "url.example", None),
            ("R2_S3_ENDPOINT_URL=HTTP://url.example/sub/path", "url.example", None),
            ("R2_S3_ENDPOINT_URL=https://url.example?foo=bar", "url.example", None),
            ("R2_S3_ENDPOINT_URL=https://url.example#frag", "url.example", None),
            ("R2_S3_ENDPOINT_URL=https://url.example:8443/sub/path", "url.example:8443", None),
            ("R2_S3_ENDPOINT_URL=https://[::1]:8443/sub/path", "[::1]:8443", None),
            ("R2_S3_ENDPOINT_URL=https://url.example   ", "url.example", "https://url.example"),
            (
                "R2_S3_ENDPOINT_URL=   https://url.example   ",
                "url.example",
                "https://url.example",
            ),
            ("AWS_ENDPOINT_URL=https://aws.example/sub", "aws.example", None),
            ("AWS_ENDPOINT_URL=   https://aws.example   ", "aws.example", "https://aws.example"),
        ):
            self._write_settings(line)
            self._restore()
            call = self._last_call()
            self.assertIn(f"&s3-server-name={expected_host}&", call["argv"][1])
            if expected_endpoint is not None:
                self.assertEqual(call["endpoint"], expected_endpoint)

        for fallback_line, expected_host, expected_endpoint in (
            (
                "R2_ACCOUNT_ID=test-account",
                "test-account.r2.cloudflarestorage.com",
                "https://test-account.r2.cloudflarestorage.com",
            ),
            ("R2_S3_ENDPOINT=host.example", "host.example", "https://host.example"),
            ("R2_S3_ENDPOINT=  host.example  ", "host.example", "https://host.example"),
            (
                "R2_ACCOUNT_ID=test-account  ",
                "test-account.r2.cloudflarestorage.com",
                "https://test-account.r2.cloudflarestorage.com",
            ),
            (
                "export AWS_ENDPOINT_URL=   https://aws.example   ",
                "aws.example",
                "https://aws.example",
            ),
        ):
            self._write_settings("R2_S3_ENDPOINT=   ", "R2_S3_ENDPOINT_URL=   ", fallback_line)
            self._restore()
            call = self._last_call()
            self.assertIn(f"&s3-server-name={expected_host}&", call["argv"][1])
            self.assertEqual(call["endpoint"], expected_endpoint)

        for bad_line in (
            "R2_S3_ENDPOINT_URL=https://",
            "R2_S3_ENDPOINT_URL=https:///onlypath",
            "R2_S3_ENDPOINT_URL=https://?foo=bar",
            "R2_S3_ENDPOINT_URL=https://#frag",
            "R2_S3_ENDPOINT_URL=https:/url.example",
            "R2_S3_ENDPOINT_URL=http:/url.example",
            "R2_S3_ENDPOINT_URL=://url.example",
            "R2_S3_ENDPOINT_URL=ftp://url.example/path",
            "R2_S3_ENDPOINT_URL=ftp:url.example",
            "R2_S3_ENDPOINT_URL=https://user:pass@url.example/path",
            "R2_S3_ENDPOINT_URL=https://url.example:",
            "R2_S3_ENDPOINT_URL=https://url.example&s3-client=minio",
            "R2_S3_ENDPOINT_URL=   ",
        ):
            self.calls.unlink(missing_ok=True)
            self._write_settings(bad_line)
            err = self._restore(expected=66)
            self.assertIn("could not resolve R2 endpoint hostname", err)
            self.assertFalse(self.calls.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
