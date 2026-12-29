# Copyright (c) 2026 Bad3r
"""What numbered lines add to the page text: names for bare links, and formulas."""

import unittest

from browser_fetch import lines

URL = "https://a.org/"


def rendered(markup: str) -> lines.Rendered:
    """Return an HTML page's numbered lines."""
    return lines.render(URL, "text/html; charset=utf-8", markup)


class LinesTest(unittest.TestCase):
    """HTML to numbered lines."""

    def test_a_link_without_text_takes_its_label(self) -> None:
        """An icon or image link can still be followed, unless nothing names it."""
        cases = {
            '<a href="/x"><img src="i.png" alt="Logo"></a>': "Logo",
            '<a href="/x" aria-label="Menu"><svg><path/></svg></a>': "Menu",
            '<a href="/x" title="Feed" aria-label=" "><img alt=""></a>': "Feed",
            '<a href="/x"><img alt="Logo"> Home</a>': "Home",
            '<a href="/x" aria-label="Copy">\u200b \ue001</a>': "Copy",
            '<a href="/x"><img hidden alt="Secret"><img alt="Shown"></a>': "Shown",
            '<a href="/x"><img alt="A\u2020\u3010B\u3011"></a>': "A B",
        }
        for markup, text in cases.items():
            with self.subTest(markup=markup):
                page = rendered(markup)
                self.assertEqual(page.lines, [f"\u30100\u2020{text}\u3011"])
                self.assertEqual(page.links, ["https://a.org/x"])
        self.assertEqual(rendered('<a href="/x"><img src="i.png"></a>').links, [])

    def test_an_anchor_without_an_address_is_ordinary_text(self) -> None:
        """Blocks in an anchor that names a place keep their shape, even when it never closes."""
        blocks = "<h2>T</h2><ul><li>a</li></ul><p>b</p>"
        shaped = ["## T", "", "  * a", "", "b"]
        for markup in (f'<a name="s">{blocks}</a>', f'<a name="s" title="Top">{blocks}'):
            with self.subTest(markup=markup):
                self.assertEqual(rendered(markup).lines, shaped)
        page = rendered('<p><a href="/x">X<a name="s" title="Top"></a> after</p>')
        self.assertEqual(page.lines, ["\u30100\u2020X\u3011 after"])

    def test_a_heading_inside_a_link_keeps_its_level(self) -> None:
        """A card link is a heading line of its own, apart from its neighbours."""
        one, two = "\u30100\u2020A\u3011", "\u30101\u2020B more\u3011"
        cases = {
            '<a href="/1"><h2>A</h2></a><a href="/2"><h3>B</h3><p>more</p></a>end': [
                f"## {one}",
                "",
                f"### {two}",
                "",
                "end",
            ],
            'See <a href="/1"><h2>A</a> rest</h2><p>end</p>': [
                "See",
                f"## {one}",
                "",
                "## rest",
                "",
                "end",
            ],
            '<ul><li><a href="/1"><h2>A</h2></a></li></ul>': [f"  * ## {one}"],
            '<h2><a href="/1">A</a> rest</h2>': [f"## {one} rest"],
            '<a href="/1"><h2></h2></a><p>end</p>': ["end"],
        }
        for markup, expected in cases.items():
            with self.subTest(markup=markup):
                self.assertEqual(rendered(markup).lines, expected)

    def test_empty_cells_keep_their_column(self) -> None:
        """A row's empty cells still count, and a row of only empty cells is left out."""
        rows = (
            "<table><tr><th></th><th>A</th><th>B</th></tr><tr><td></td><td></td></tr>"
            "<tr><td>Speed</td><td></td><td>2</td></tr>"
            "<tr><td><p>x</p></td><td>y</td></tr></table>"
        )
        self.assertEqual(rendered(rows).lines, ["| A | B", "Speed |  | 2", "x", "", "y"])

    def test_a_host_cannot_break_its_marker(self) -> None:
        """Marker characters in a link's host are blanked, and its URL keeps them."""
        page = rendered('<a href="https://x\u30109\u2020b.org/">B</a>')
        self.assertEqual(page.lines, ["\u30100\u2020B\u2020x 9 b.org\u3011"])
        self.assertEqual(page.links, ["https://x\u30109\u2020b.org/"])

    def test_a_formula_is_its_tex_once(self) -> None:
        """TeX replaces the symbols beside it, and hidden parts stay out."""
        symbols = "<mrow><msup><mi>x</mi><mn>2</mn></msup></mrow>"
        tex = '<annotation encoding="application/x-tex">x^2</annotation>'
        cases = {
            f"<math><semantics>{symbols}{tex}</semantics></math>": "x^2",
            f'<math alttext="x^{{2}}"><semantics>{symbols}{tex}</semantics></math>': "x^2",
            f'<math alttext="x^{{2}}">{symbols}</math>': "x^{2}",
            f'<math>{symbols}<annotation encoding="text/plain">sq</annotation></math>': "x2",
            f"<math>{symbols}<annotation-xml><ci>x</ci></annotation-xml></math>": "x2",
            f"<math>{symbols}{tex.replace(' ', ' hidden ', 1)}</math>": "x2",
            "<math><math hidden><mi>secret</mi></math><mi>y</mi></math>": "y",
        }
        for markup, text in cases.items():
            with self.subTest(markup=markup):
                self.assertEqual(rendered(f"<p>If {markup} holds</p>").lines, [f"If {text} holds"])
        self.assertEqual(
            rendered(f'<p><a href="/x">On {symbols}<math>{symbols}{tex}</math></a></p>').lines,
            ["\u30100\u2020On x2x^2\u3011"],
        )

    def test_an_unclosed_formula_keeps_the_rest_of_the_page(self) -> None:
        """A formula that never ends hides nothing after it."""
        page = rendered('<p>A <math alttext="t"><mi>x</mi></p><p><a href="/x">B</a></p>')
        self.assertEqual(page.lines, ["A x", "", "\u30100\u2020B\u3011"])

    def test_text_that_looks_like_a_marker_is_not_one(self) -> None:
        """A page quoting a marker names no link, and other brackets stay as they are."""
        page = rendered("<p>\u30103\u2020source\u3011 \u3010note\u3011 a\u2020</p>")
        self.assertEqual(page.lines, ["\u30163\u2020source\u3011 \u3010note\u3011 a\u2020"])
        quoted = "\u30103\u2020source\u3011"
        for markup in (
            "<p>\u3010<b>3</b>\u2020source\u3011</p>",
            "<p>\u30103<b>\u2020source\u3011</b></p>",
            f'<math alttext="{quoted}"></math>',
        ):
            with self.subTest(markup=markup):
                self.assertEqual(rendered(markup).lines, ["\u30163\u2020source\u3011"])
        self.assertEqual(
            rendered("<p>\u3010<b>key</b>\u3011 \ufdd03\u2020x\u3011</p>").lines,
            ["\u3010key\u3011 3\u2020x\u3011"],
        )
        self.assertEqual(
            lines.render(URL, "text/plain", quoted).lines, ["\u30163\u2020source\u3011"]
        )

    def test_long_lines_keep_markers_whole(self) -> None:
        """A link around an article, and links without spaces between them, keep whole markers."""
        text = " ".join(["word"] * 400)
        long = rendered(f'<p>See <a href="https://b.org/">{text}</a> after</p>').lines
        self.assertEqual(" ".join(long).count("word"), 400)
        tags = rendered("".join(f'<a href="/{n}">Tag</a>' for n in range(500))).lines
        self.assertEqual("".join(tags).count("Tag"), 500)
        for line in long + tags:
            self.assertLessEqual(len(line), lines.SEGMENT_CHARS)
            self.assertEqual(line.count("\u3010"), line.count("\u3011"))
            self.assertRegex(line, "^[^\u3011]*(\u3010|$)")

    def test_endless_nesting_stays_small(self) -> None:
        """Unclosed lists and quotes stop indenting, so the text grows with the page."""
        for tag in ("<ul><li>a", "<blockquote>a"):
            with self.subTest(tag=tag):
                self.assertLess(len(rendered(tag * 5000).numbered()), 5000 * 60)

    def test_html_is_recognized_as_the_fetch_does(self) -> None:
        """XHTML, and a type whose charset lacks its semicolon, are HTML."""
        for kind in ("application/xhtml+xml", "text/html charset=utf-8"):
            with self.subTest(kind=kind):
                self.assertEqual(lines.render(URL, kind, "<p>a</p>").lines, ["a"])


if __name__ == "__main__":
    unittest.main()
