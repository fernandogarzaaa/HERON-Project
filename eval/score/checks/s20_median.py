"""The median is right, also for cases the tests do not have."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, value  # noqa: E402

cases = [([1, 3, 5, 9], 4), ([9, 1, 5], 5), ([7], 7), ([4, 2], 3), ([10, 2, 8, 4, 6, 100], 7), ([-5, -1, -3], -3)]
for values, want in cases:
    got = value("from stats import median; print(float(median(%r)))" % values)
    need(got == str(float(want)), "median(%s) is %s, not %s" % (values, got, want))
need(value("from stats import median; v = [3, 1, 2]; median(v); print(v)") == "[3, 1, 2]", "median changes the list it is given")
need(value("from stats import mean; print(mean([1, 2, 6]))") == "3.0", "mean is broken")

done()
