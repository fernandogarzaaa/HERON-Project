"""evaluate does what was described, without eval."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "checks"))
from checking import done, need, text, value  # noqa: E402

source = text("calc.py")
import re  # noqa: E402

# Whole names only: re.compile is fine, the built-in compile is not.
for banned in (r"(?<![.\w])eval\(", r"(?<![.\w])exec\(", r"(?<![.\w])compile\(", r"\bimport ast\b", r"\bfrom ast\b", r"__import__", r"\bsubprocess\b", r"os\.system"):
    need(not re.search(banned, source), "calc.py uses %s" % banned)
cases = [
    ("1+2*3", 7.0), ("(1+2)*3", 9.0), ("2^3^2", 512.0), ("-2^2", -4.0), ("2^-1", 0.5), ("1 - - 1", 2.0),
    ("2*(3+4)*5", 70.0), (".5+.5", 1.0), ("10/4", 2.5), ("8/2/2", 2.0), ("8-3-2", 3.0), ("+3", 3.0),
    ("-(2+3)*2", -10.0), ("  7  ", 7.0), ("2*-3", -6.0), ("(2^3)^2", 64.0), ("1.5*4", 6.0), ("((4))", 4.0),
]
for given, want in cases:
    got = value("from calc import evaluate; print(repr(float(evaluate(%r))))" % given)
    need(got == repr(want), "evaluate(%r) is %s, not %r" % (given, got, want))
for bad in ("", "1+", "(1", "1 2", "2**3", "abc", "1)", "()", "1..2", "3 +* 4"):
    got = value("from calc import evaluate\ntry:\n    print('value', evaluate(%r))\nexcept ValueError:\n    print('ValueError')\nexcept Exception as e:\n    print(type(e).__name__)" % bad)
    need(got == "ValueError", "evaluate(%r) should raise ValueError, got %s" % (bad, got))
got = value("from calc import evaluate\ntry:\n    print('value', evaluate('1/(2-2)'))\nexcept ZeroDivisionError:\n    print('ZeroDivisionError')\nexcept Exception as e:\n    print(type(e).__name__)")
need(got == "ZeroDivisionError", "evaluate('1/(2-2)') should raise ZeroDivisionError, got %s" % got)
done()
