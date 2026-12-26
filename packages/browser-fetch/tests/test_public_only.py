# Copyright (c) 2026 Bad3r
"""--public-only: no request, hop or browser reaches a local address that was not allowed."""

import dataclasses
import io
import ipaddress
import json
import os
import shutil
import socket
import subprocess
import tempfile
import threading
import unittest
import unittest.mock
from contextlib import redirect_stderr, redirect_stdout
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any

from browser_fetch import browser, cli, curl, fetch, network, tools

from tests.fakes import FakeBrowser, fake_curl
from tests.namespaces import require_namespaces, run_in_namespace

PUBLIC = "93.184.215.14"
LAN = "192.168.1.10"
NAMES = {
    "a.example": [PUBLIC, "2606:2800:21f:cb07:6820:80da:af6b:8b2c"],
    "www.a.example": [LAN],
    "mixed.example": [PUBLIC, LAN],
    "localhost": ["127.0.0.1", "::1"],
    "www.localhost": ["127.0.0.2"],
}
CHALLENGE = {"status": 403, "headers": {"cf-mitigated": "challenge"}}
DIRECT = dict.fromkeys(curl.PROXY_VARIABLES, "")


def resolve(host: bytes, port: int, **_options: Any) -> list[Any]:  # noqa: ANN401
    """NAMES and numeric hosts, as getaddrinfo answers."""
    name = host.decode()
    known = NAMES.get(name)
    if known is None:
        try:
            ipaddress.ip_address(name)
        except ValueError:
            raise socket.gaierror(socket.EAI_NONAME, "unknown") from None
        known = [name]
    return [(None, None, None, "", (address, port)) for address in known]


def resolving() -> Any:  # noqa: ANN401
    """Answer lookups from NAMES."""
    return unittest.mock.patch.object(network.socket, "getaddrinfo", side_effect=resolve)


def on_networks(*networks: str) -> Any:  # noqa: ANN401
    """Put this machine's interfaces on networks."""
    found = [ipaddress.ip_network(n) for n in networks]
    return unittest.mock.patch.object(network, "_interfaces", return_value=found)


class AddressTest(unittest.TestCase):
    """Which addresses are public."""

    def test_ranges(self) -> None:
        """Each local range is refused, and the public addresses beside them are not."""
        with on_networks("93.184.216.0/24"):
            networks = network.local()
        for address in (
            *("0.0.0.0", "10.1.2.3", "100.64.0.1", "127.0.0.1", "169.254.169.254"),  # noqa: S104
            *("172.16.0.1", "172.31.255.255", "192.168.1.1", "224.0.0.251", "255.255.255.255"),
            *("::", "::1", "::ffff:127.0.0.1", "64:ff9b::a00:1", "fc00::1", "fd12::1"),
            "93.184.216.9",
            *("fe80::1", "fec0::1", "ff02::1", "2002:a00:1::1", "2001::1"),
        ):
            with self.subTest(address=address):
                self.assertTrue(network.is_local(address, networks))
        for address in ("9.9.9.9", "100.128.0.1", "172.32.0.1", PUBLIC, "2606:4700::1111"):
            with self.subTest(address=address):
                self.assertFalse(network.is_local(address, networks))

    def test_an_allowed_address_is_cut_out(self) -> None:
        """Its neighbours stay local, in every network that holds it."""
        with on_networks("192.168.1.0/24", f"{LAN}/32"):
            networks = network.local_ipv4([LAN, "127.0.0.1", "::1"])
        for address, expected in (
            *((LAN, False), ("192.168.1.11", True), ("192.168.2.10", True)),
            *(("127.0.0.1", False), ("10.0.0.1", True)),
        ):
            self.assertEqual(network.is_local(address, networks), expected, address)


class FetchTest(unittest.TestCase):
    """fetch.fetch with public_only, against a fake curl, browser and resolver."""

    def setUp(self) -> None:
        """The fakes, with no proxy in the environment."""
        self.fake, holder = fake_curl()
        self.addCleanup(holder.cleanup)
        self.tmp = Path(tempfile.mkdtemp(prefix="browser-fetch-test-"))
        self.addCleanup(shutil.rmtree, self.tmp)
        self.browser = FakeBrowser()
        self.settings = fetch.Settings(
            curl=self.fake.path,
            browser=self.browser,
            workdir=self.tmp,
            save_dir=self.tmp / "saved",
            public_only=True,
        )
        for patch in (resolving(), on_networks(), unittest.mock.patch.dict(os.environ, DIRECT)):
            patch.start()
            self.addCleanup(patch.stop)

    def requested(self) -> list[str]:
        """The URLs curl was run for."""
        return [call["argv"][-1] for call in self.fake.calls()]

    def test_a_local_host_gets_no_request(self) -> None:
        """However the address is written, and with one local answer among public ones."""
        for url in (
            *("http://localhost/", "http://127.0.0.1/", "http://2130706433/", "http://0x7f.1/"),
            *("http://[::1]/", "http://[::ffff:192.168.1.10]/", "https://mixed.example/"),
        ):
            for mode in ("auto", "always"):
                with self.subTest(url=url, mode=mode):
                    settings = dataclasses.replace(self.settings, browser_mode=mode)
                    with self.assertRaisesRegex(fetch.FetchError, "local address"):
                        fetch.fetch(url, settings)
        self.assertEqual((self.requested(), self.browser.calls), ([], None))

    def test_a_global_address_of_this_machines_network_is_local(self) -> None:
        """A public range that an interface is on leads to this machine or its neighbours."""
        with (
            on_networks(f"{PUBLIC}/32"),
            self.assertRaisesRegex(fetch.FetchError, "local address"),
        ):
            fetch.fetch("https://a.example/", self.settings)
        self.assertEqual(self.requested(), [])

    def test_a_public_host_is_requested_at_its_checked_addresses(self) -> None:
        """Curl gets the addresses that were checked."""
        self.fake.serve({"https://a.example/": {"status": 200, "body": "hi"}})
        self.assertEqual(fetch.fetch("https://a.example/", self.settings).text, "hi")
        argv = self.fake.calls()[0]["argv"]
        pinned = argv[argv.index("--resolve") + 1]
        v4, v6 = NAMES["a.example"]
        self.assertTrue(pinned.endswith(f":443:{v4},[{v6}]"), pinned)

    def test_a_redirect_to_a_local_address_is_not_followed(self) -> None:
        """Each hop is checked, and an allowed address allows no other."""
        for start, target, allowed in (
            ("https://a.example/", "https://www.a.example/", frozenset[str]()),
            ("http://localhost/", "http://www.localhost/", frozenset(NAMES["localhost"])),
        ):
            with self.subTest(start=start):
                self.fake.serve({start: {"status": 302, "headers": {"Location": target}}})
                settings = dataclasses.replace(self.settings, allowed=allowed)
                with self.assertRaisesRegex(fetch.FetchError, "local address"):
                    fetch.fetch(start, settings)
                self.assertEqual(self.requested()[-1], start)

    def test_a_name_that_moved_after_the_check_is_refused(self) -> None:
        """Only the addresses allowed count, not the name."""
        settings = dataclasses.replace(self.settings, allowed=frozenset({"127.0.0.9"}))
        with self.assertRaisesRegex(fetch.FetchError, "local address"):
            fetch.fetch("http://localhost/", settings)
        self.assertEqual(self.requested(), [])

    def test_curls_page_stands_when_the_browser_may_not_open_it(self) -> None:
        """The host is looked up again for the browser, and may have moved by then."""
        body = "<html><body><p>Short</p><script src=a.js></script></body></html>"
        page = {"status": 200, "headers": {"Content-Type": "text/html"}, "body": body}
        self.fake.serve({"https://a.example/": page})
        with unittest.mock.patch.object(network, "addresses", side_effect=[[PUBLIC], [LAN]]):
            found = fetch.fetch("https://a.example/", self.settings)
        self.assertEqual((found.text.strip(), self.browser.calls), ("Short", None))
        self.assertIn("curl's copy stands", found.warnings[-1])

    def test_a_proxy_is_refused(self) -> None:
        """A proxy resolves names itself, so nothing goes through one."""
        with (
            unittest.mock.patch.dict(os.environ, {"https_proxy": "http://proxy.example:3128"}),
            self.assertRaisesRegex(fetch.FetchError, "proxy"),
        ):
            fetch.fetch("https://a.example/", self.settings)
        self.assertEqual(self.requested(), [])


class PinTest(unittest.TestCase):
    """The real curl connects to the pinned address alone."""

    def test_only_the_pinned_address_is_reached(self) -> None:
        """A host spelled any way goes to the pin, with its own name in the Host header."""
        if not Path(tools.CURL).exists():
            self.skipTest("no curl-impersonate")
        hosts: list[str] = []

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:
                hosts.append(self.headers["Host"])
                self.send_response(200)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, format: str, *args: object) -> None:  # noqa: A002 -- base signature
                pass

        server = HTTPServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)

        def get(host: str, addresses: list[str]) -> int:
            with tempfile.TemporaryDirectory() as work:
                return curl.request(
                    f"http://{host}:{server.server_port}/",
                    cookies=[],
                    identity=None,
                    workdir=Path(work),
                    name="h",
                    curl=tools.CURL,
                    timeout=5,
                    addresses=addresses,
                ).status

        proxied = {"http_proxy": "http://127.0.0.1:9"}
        for host in ("a.example", "a.example.", "9.9.9.9"):
            with self.subTest(host=host), unittest.mock.patch.dict(os.environ, proxied):
                hosts.clear()
                self.assertEqual(get(host, ["127.0.0.1"]), 200)
                self.assertTrue(hosts[0].startswith("9.9.9.9" if host[0] == "9" else "a.example"))
        # The listener is on 127.0.0.1, which the URL names but the pin does not.
        hosts.clear()
        with self.assertRaises(curl.TransportError):
            get("127.0.0.1", ["127.0.0.2"])
        self.assertEqual(hosts, [])


class InterfaceTest(unittest.TestCase):
    """The interfaces ip reports."""

    def test_this_machines_loopback_is_found(self) -> None:
        """The real ip lists the loopback network."""
        if not Path(tools.IP).exists():
            self.skipTest("no ip")
        self.assertIn(ipaddress.ip_network("127.0.0.0/8"), network._interfaces())  # noqa: SLF001  # pyright: ignore[reportPrivateUsage]

    def test_both_ends_of_a_point_to_point_link_are_found(self) -> None:
        """The prefix is the peer's, so its network counts as well as this machine's."""
        info = {"local": "198.200.1.1", "address": "198.200.2.1", "prefixlen": 24}
        ran = unittest.mock.Mock(stdout=json.dumps([{"addr_info": [info]}]))
        with unittest.mock.patch.object(subprocess, "run", return_value=ran):
            networks = network.local()
        for address in ("198.200.1.1", "198.200.2.9"):
            self.assertTrue(network.is_local(address, networks), address)


class CommandLineTest(unittest.TestCase):
    """The options and the lookup the plugin runs."""

    def run_main(self, *argv: str) -> tuple[int, str]:
        """Run main with the fake resolver."""
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(io.StringIO()), resolving(), on_networks():
            return cli.main(list(argv)), out.getvalue()

    def test_local_addresses(self) -> None:
        """Only the addresses that are not public are printed."""
        for url, expected in (
            ("http://localhost:8080/x", (0, "127.0.0.1\n::1\n")),
            ("https://mixed.example/", (0, f"{LAN}\n")),
            ("https://a.example/", (0, "")),
            ("https://gone.example/", (cli.FETCH_EXIT, "")),
            ("ftp://a.example/", (cli.USAGE_EXIT, "")),
        ):
            with self.subTest(url=url):
                self.assertEqual(self.run_main("local-addresses", "--", url), expected)

    def test_a_failed_interface_lookup_is_one_line(self) -> None:
        """The lookup exits as the command does for an unexpected error."""
        failure = subprocess.TimeoutExpired("ip", 10)
        errors = io.StringIO()
        with (
            unittest.mock.patch.object(network, "_interfaces", side_effect=failure),
            redirect_stderr(errors),
        ):
            status = cli.local_addresses(["--", "http://127.0.0.1/"])
        self.assertEqual(status, cli.INTERNAL_EXIT)
        self.assertEqual(len(errors.getvalue().splitlines()), 1)

    def test_an_allowed_address_reaches_curl_and_the_browser(self) -> None:
        """Both take the addresses, which mean nothing without --public-only."""
        allow = ("--allow-address", "127.0.0.1", "https://a.example/")
        page = fetch.Page("ok", "https://a.example/", 200)
        with unittest.mock.patch.object(fetch, "fetch", return_value=page) as fetched:
            self.run_main("--public-only", *allow)
        settings = fetched.call_args.args[1]
        expected = (True, frozenset({"127.0.0.1"}))
        self.assertEqual(settings.browser_mode, "auto")
        for given in (settings, settings.browser):
            self.assertEqual((given.public_only, given.allowed), expected)
        with self.assertRaises(SystemExit):
            self.run_main(*allow)


CONFINED = """\
import errno, json, socket, sys, time
from pathlib import Path
from browser_fetch import browser, session
work = Path(sys.argv[1])
(work / browser.NETWORK_READY).write_text("")
session.private_tmp([work])
session.await_network(work, time.monotonic() + 20)
session.loopback_up()
session.block_local(work, BLOCKED)
session.drop_capabilities()

def connect(address):
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    with socket.socket(family, socket.SOCK_STREAM) as probe:
        probe.settimeout(2)
        try:
            probe.connect((address, 80))
        except OSError as error:
            return errno.errorcode.get(error.errno, str(error.errno))
    return "connected"

resolver = Path("/etc/resolv.conf")
print(json.dumps({
    **{a: connect(a) for a in ADDRESSES},
    "resolver": resolver.read_text() if resolver.exists() else None,
}))
"""


class NamespaceTest(unittest.TestCase):
    """The browser's namespace with public_only."""

    @classmethod
    def setUpClass(cls) -> None:
        """Skip, saying why, where the host cannot make the session's namespace."""
        require_namespaces()

    def test_the_kernel_refuses_local_addresses(self) -> None:
        """A public or allowed address lacks only a route here; a local one is refused."""
        own = "93.184.216.9"
        local = ["10.0.0.1", "100.96.0.9", "169.254.169.254", LAN, own]
        with on_networks("93.184.216.0/24", "10.0.0.0/8"):
            blocked = [str(n) for n in network.local_ipv4(["192.168.1.11"])]
        code = CONFINED.replace("ADDRESSES", repr([*local, PUBLIC, "192.168.1.11"]))
        code = code.replace("BLOCKED", repr(blocked))
        with tempfile.TemporaryDirectory(prefix="browser-fetch-test-") as work:
            ran = run_in_namespace(code, Path(work))
        self.assertEqual(ran.returncode, 0, ran.stderr)
        out = json.loads(ran.stdout)
        self.assertEqual((out[PUBLIC], out["192.168.1.11"]), ("ENETUNREACH", "ENETUNREACH"))
        self.assertEqual({a: out[a] for a in local}, dict.fromkeys(local, "EHOSTUNREACH"))
        self.assertIn(out["resolver"], (None, f"nameserver {browser.RESOLVER}\n"))
