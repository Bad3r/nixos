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
            '<a href="/x"><img alt="A\u2020\u3010B\u3011"></a>': "A B",
        }
        for markup, text in cases.items():
            with self.subTest(markup=markup):
                page = rendered(markup)
                self.assertEqual(page.lines, [f"\u30100\u2020{text}\u3011"])
                self.assertEqual(page.links, ["https://a.org/x"])
        self.assertEqual(rendered('<a href="/x"><img src="i.png"></a>').links, [])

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
            f'<math alttext="x^{{2}}"><semantics>{symbols}{tex}</semantics></math>': "x^{2}",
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


if __name__ == "__main__":
    unittest.main()
