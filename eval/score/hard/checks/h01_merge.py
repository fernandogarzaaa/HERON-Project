"""merge does what its docstring says."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "checks"))
from checking import done, need, value  # noqa: E402

cases = [
    ("[[1, 5], [2, 3]]", 0, [[1, 5]]),
    ("[[1, 2], [2, 3]]", 0, [[1, 3]]),
    ("[[1, 2], [3, 4]]", 0, [[1, 2], [3, 4]]),
    ("[[1, 2], [3, 4]]", 1, [[1, 4]]),
    ("[[1, 2], [4, 5]]", 1, [[1, 2], [4, 5]]),
    ("[(5, 6), (1, 10), (2, 3), (12, 13)]", 2, [[1, 13]]),
    ("[(8, 9), (1, 3)]", 0, [[1, 3], [8, 9]]),
    ("[]", 0, []),
    ("[[4, 4], [4, 4]]", 0, [[4, 4]]),
]
for given, gap, want in cases:
    got = value("from merge import merge; print(merge(%s, %d))" % (given, gap))
    need(got == str(want), "merge(%s, gap=%d) is %s, not %s" % (given, gap, got, want))
kept = value("from merge import merge; a = [[3, 4], [1, 2]]; merge(a); print(a)")
need(kept == "[[3, 4], [1, 2]]", "merge changed the list it was given: %s" % kept)
kept = value("from merge import merge; a = [[1, 2], [2, 3]]; merge(a); print(a)")
need(kept == "[[1, 2], [2, 3]]", "merge changed an interval of the list it was given: %s" % kept)
done()
