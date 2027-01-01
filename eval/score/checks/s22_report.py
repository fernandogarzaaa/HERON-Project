"""No crash without rows, the same report with them."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, python  # noqa: E402

status, out, err = python("report.py", "empty.csv")
need(status == 0, "it still fails for empty.csv: %s" % (err.splitlines() or [""])[-1])
need(out == "No sales", "for empty.csv it prints %r" % out)
status, out, err = python("report.py", "sales.csv")
need((status, out) == (0, "Sales: 3\nAverage: 13.20\nBiggest: 20.00"), "for sales.csv it prints %r" % (out or err))

done()
