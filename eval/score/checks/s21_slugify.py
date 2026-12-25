"""slugify does what was described."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, value  # noqa: E402

cases = [
    ("Hello, World!", "hello-world"),
    ("  Crème brûlée -- à la carte  ", "creme-brulee-a-la-carte"),
    ("Top 10 (ten) tips", "top-10-ten-tips"),
    ("???", ""),
    ("The quick brown fox jumps over the lazy dog again", "the-quick-brown-fox-jumps-over-the-lazy"),
    ("a" * 50, "a" * 40),
    ("Already-a-slug", "already-a-slug"),
]
for title, want in cases:
    got = value("import ast; from slugify import slugify; print(slugify(ast.literal_eval(%r)))" % ascii(title))
    need(got == want, "slugify(%r) is %r, not %r" % (title, got, want))

done()
