"""--json works before and after the file, and the plain form is as before."""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, python  # noqa: E402

status, out, _ = python("wordcount.py", "poem.txt")
need((status, out) == (0, "3 lines, 9 words, 48 characters"), "without --json it prints %r" % out)
for args in (("--json", "poem.txt"), ("poem.txt", "--json")):
    status, out, err = python("wordcount.py", *args)
    need(status == 0, "with %s it fails: %s" % (" ".join(args), (err.splitlines() or [""])[-1]))
    try:
        got = json.loads(out)
    except ValueError:
        got = out
    need(got == {"lines": 3, "words": 9, "characters": 48}, "with %s it prints %r" % (" ".join(args), out))
status, _, _ = python("wordcount.py")
need(status == 2, "without a file it no longer exits with 2")

done()
