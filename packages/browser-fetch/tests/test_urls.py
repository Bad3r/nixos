# Copyright (c) 2026 Bad3r
"""URL checks and the redirect policy."""

import unittest

from browser_fetch import urls


class CheckUrlTest(unittest.TestCase):
    """Which URLs WebFetch takes, each requested with its own scheme."""

    def test_http_is_kept(self) -> None:
        """A plain http URL is requested over http, its scheme's default port dropped."""
        self.assertEqual(urls.check_url("http://example.org/a?b=1"), "http://example.org/a?b=1")
        self.assertEqual(urls.check_url("http://example.org:80/"), "http://example.org/")
        self.assertEqual(urls.check_url("http://example.org:443/"), "http://example.org:443/")
        self.assertEqual(urls.check_url("https://example.org:443/"), "https://example.org/")
        self.assertEqual(urls.check_url("http://example.org:8080/"), "http://example.org:8080/")

    def test_https_is_kept(self) -> None:
        """An https URL passes unchanged."""
        self.assertEqual(urls.check_url("https://example.org/x#y"), "https://example.org/x#y")

    def test_rejected(self) -> None:
        """Credentials, other schemes, overlong URLs and bad ports are WebFetch's invalid URL."""
        for bad in (
            "https://user:pw@example.org/",
            "ftp://example.org/",
            "file:///etc/passwd",
            "https://example.org:99999/",
            "https://example.org/" + "a" * 2000,
        ):
            with self.subTest(bad=bad), self.assertRaisesRegex(urls.UrlError, "^Invalid URL$"):
                urls.check_url(bad)

    def test_local_and_dotless_hosts_are_taken(self) -> None:
        """Loopback, private, link-local and dotless hosts are URLs like any other."""
        for given, wanted in (
            ("http://localhost:8000/", "http://localhost:8000/"),
            ("http://router/status", "http://router/status"),
            ("http://127.0.0.1:3000/", "http://127.0.0.1:3000/"),
            ("http://10.0.0.1/", "http://10.0.0.1/"),
            ("https://192.168.1.10/a", "https://192.168.1.10/a"),
            ("http://169.254.169.254/latest", "http://169.254.169.254/latest"),
            ("http://100.96.0.9/", "http://100.96.0.9/"),
        ):
            with self.subTest(url=given):
                self.assertEqual(urls.check_url(given), wanted)

    def test_ipv6_literals_are_serialized_as_the_url_standard_does(self) -> None:
        """Lowercase hex pieces, embedded IPv4 in hex, the first longest zero run compressed."""
        for given, wanted in (
            ("http://[::1]:8080/", "http://[::1]:8080/"),
            ("http://[::ffff:127.0.0.1]/x", "http://[::ffff:7f00:1]/x"),
            ("https://[2001:DB8::1]/", "https://[2001:db8::1]/"),
            ("http://[fd00:0:0:0:0:0:0:1]/", "http://[fd00::1]/"),
            ("http://[1:0:0:0:2:0:0:0]/", "http://[1::2:0:0:0]/"),
            ("http://[1:0:2:3:4:5:6:7]/", "http://[1:0:2:3:4:5:6:7]/"),
            ("http://[0:0:0:0:0:0:0:0]/", "http://[::]/"),
        ):
            with self.subTest(url=given):
                self.assertEqual(urls.check_url(given), wanted)

    def test_bad_ipv6_literals_are_invalid(self) -> None:
        """A zone ID or a malformed literal is WebFetch's invalid URL, as the URL parser says."""
        for bad in ("http://[fe80::1%25eth0]/", "http://[::g]/", "http://[1:2:3:4:5:6:7:8:9]/"):
            with self.subTest(bad=bad), self.assertRaisesRegex(urls.UrlError, "^Invalid URL$"):
                urls.check_url(bad)

    def test_hosts_are_serialized_as_the_url_standard_does(self) -> None:
        """Unicode names become A-labels, numeric hosts dotted quads, case folds."""
        self.assertEqual(
            urls.check_url("https://Bücher.example/a"), "https://xn--bcher-kva.example/a"
        )
        self.assertEqual(urls.check_url("http://0x7f.1/"), "http://127.0.0.1/")
        self.assertEqual(urls.check_url("https://EXAMPLE.org/"), "https://example.org/")
        with self.assertRaises(urls.UrlError):
            urls.check_url("https://1.2.3.999/")

    def test_names_that_browsers_accept(self) -> None:
        """Node's URL parser gives the same answers."""
        for host, wanted in {
            "i\u2764.ws": "xn--i-7iq.ws",
            "my_shop.b\u00fccher.example": "my_shop.xn--bcher-kva.example",
            "fa\u00df.example": "xn--fa-hia.example",
            "\uff11\uff12\uff17.0.0.1": "127.0.0.1",
            "\u4f8b\u3048\u3002\u30c6\u30b9\u30c8": "xn--r8jz45g.xn--zckzah",
            "\u0915\u094d\u200d.example": "xn--11b6iy14e.example",
            "xn--bcher-kva.b\u00fccher.example": "xn--bcher-kva.xn--bcher-kva.example",
            "\u05d0.example": "xn--4db.example",
            "\u039d\u0395\u039f\u03a3-\u0391.example": "xn----zlbk5aly.example",
            "user@[2001:DB8::1]:8443": "2001:db8::1",
        }.items():
            with self.subTest(host=host):
                self.assertEqual(urls.request_host(f"https://{host}/"), wanted)

    def test_names_that_browsers_refuse(self) -> None:
        """Signs and underscores in numbers, and characters no name can hold."""
        for host in (
            "-1.0.0.1",
            "1_0.0.0.1",
            "a\uff05b.example",
            "\u05d0a.example",
            "\u0301a.example",
            "\U0001f469\u200d\U0001f469.ws",
            "xn--\u00fc.example",
            "xn--a-zhc.b\u00fccher.example",
            "xn---tda.b\u00fccher.example",
            "xn--xn---3ra.b\u00fccher.example",
            "\u05d0.a-.example",
            "\u00ad",
        ):
            with self.subTest(host=host), self.assertRaises(urls.UrlError):
                urls.request_host(f"https://{host}/")

    def test_dot_segments_are_resolved_as_the_url_standard_does(self) -> None:
        """The URL names the path a browser requests, in the request and after a redirect."""
        for given, wanted in (
            ("/a/../b", "/b"),
            ("/a/./b", "/a/b"),
            ("/a/%2E%2e/b", "/b"),
            ("/a/.%2e/b/%2e", "/b/"),
            ("/a/b/..", "/a/"),
            ("/a/..", "/"),
            ("/../../a", "/a"),
            ("/a//../b", "/a/b"),
            ("/a/.../b/..c", "/a/.../b/..c"),
            ("/a?x=/../y", "/a?x=/../y"),
            ("/a/b/%2e%2e/../c", "/c"),
            (r"/a\b\..\c?d\e#f\g", r"/a/c?d\e#f\g"),
            ("", ""),
        ):
            with self.subTest(path=given):
                self.assertEqual(
                    urls.check_url(f"https://example.org{given}"), f"https://example.org{wanted}"
                )
                self.assertEqual(
                    urls.join("https://example.org", given), f"https://example.org{wanted}"
                )

    def test_bytes_that_are_not_utf8_are_compared(self) -> None:
        """An argument's stray byte equals its escape instead of raising."""
        self.assertEqual(
            urls.canonical("https://a.example/\udcff?\udcfe", decode=False),
            "https://a.example/%FF?%FE",
        )

    def test_join_keeps_empty_segments(self) -> None:
        """A relative link leaves the empty segments of the page's path alone."""
        base = "https://a.example/web/https://b.example/dir/page?q=/x"
        for given, wanted in (
            ("other", "/web/https://b.example/dir/other"),
            ("./x//y?z", "/web/https://b.example/dir/x//y?z"),
            ("../..", "/web/https://"),
            ("../../..", "/web/https:/"),
            ("?z", "/web/https://b.example/dir/page?z"),
            ("/z", "/z"),
        ):
            with self.subTest(given=given):
                self.assertEqual(urls.join(base, given), f"https://a.example{wanted}")
        self.assertEqual(urls.join("https://a.example", "b"), "https://a.example/b")

    def test_join_encodes(self) -> None:
        """What browsers encode is encoded, escapes and the host stay."""
        self.assertEqual(
            urls.join("https://a.example/", """/"<>^`{}|'[]?"<>^`{}|'[]#"<>^`{}|'[]"""),
            "https://a.example/%22%3C%3E%5E%60%7B%7D|'[]?%22%3C%3E^`{}|%27[]#%22%3C%3E^%60{}|'[]",
        )
        self.assertEqual(
            urls.join("https://a.example/", "https://bücher.example/a b/é%2F?q=ü&r=[1]#ö"),
            "https://bücher.example/a%20b/%C3%A9%2F?q=%C3%BC&r=[1]#%C3%B6",
        )

    def test_a_given_url_is_encoded(self) -> None:
        """A URL with spaces or non-ASCII characters is requested as browsers do."""
        for given, wanted in (
            ("/My File.pdf?q=a b#c d", "/My%20File.pdf?q=a%20b#c%20d"),
            ("/é/a%20b%2Fc?q=ü'", "/%C3%A9/a%20b%2Fc?q=%C3%BC%27"),
            ("/a \n", "/a"),
        ):
            with self.subTest(given=given):
                self.assertEqual(
                    urls.check_url(f" https://example.org{given}"), f"https://example.org{wanted}"
                )
                self.assertEqual(
                    urls.join("https://example.org", given), f"https://example.org{wanted}"
                )

    def test_the_length_limit_is_the_callers(self) -> None:
        """A URL past WebFetch's limit is refused, unless the caller sets no limit."""
        long = "https://example.org/" + "a" * urls.MAX_URL_LENGTH
        with self.assertRaises(urls.UrlError):
            urls.check_url(long)
        self.assertEqual(urls.check_url(long, None), long)


class RedirectTest(unittest.TestCase):
    """Which redirects are followed and which are reported."""

    def test_same_host_and_www(self) -> None:
        """The same host, with or without www., is followed."""
        self.assertTrue(urls.redirect_allowed("https://a.example/x", "https://a.example/y"))
        self.assertTrue(urls.redirect_allowed("https://a.example/", "https://www.a.example/"))
        self.assertTrue(urls.redirect_allowed("https://www.a.example/", "https://a.example/z"))
        self.assertTrue(
            urls.redirect_allowed("https://xn--bcher-kva.example/", "https://b\u00fccher.example/x")
        )

    def test_other_host(self) -> None:
        """Another host or a subdomain is reported."""
        self.assertFalse(urls.redirect_allowed("https://a.example/", "https://b.example/"))
        self.assertFalse(urls.redirect_allowed("https://a.example/", "https://cdn.a.example/"))
        self.assertFalse(urls.redirect_allowed("https://a.example/", "https://1.2.3.999/"))

    def test_scheme_port_credentials(self) -> None:
        """A scheme or port change and credentials are reported, save http to https."""
        self.assertFalse(urls.redirect_allowed("https://a.example/", "http://a.example/"))
        self.assertTrue(urls.redirect_allowed("http://a.example/", "https://a.example/"))
        self.assertTrue(urls.redirect_allowed("http://a.example/", "https://www.a.example/x"))
        self.assertFalse(urls.redirect_allowed("http://a.example:8080/", "https://a.example/"))
        self.assertFalse(urls.redirect_allowed("https://a.example/", "https://a.example:8443/"))
        self.assertTrue(urls.redirect_allowed("https://a.example/", "https://a.example:443/"))
        self.assertFalse(urls.redirect_allowed("https://a.example/", "https://u:p@a.example/"))

    def test_leaving_documentation_path(self) -> None:
        """A same-host redirect out of a subtree the built-in preapproves is followed."""
        self.assertTrue(urls.redirect_allowed("https://go.dev/doc/x", "https://go.dev/blog/y"))
