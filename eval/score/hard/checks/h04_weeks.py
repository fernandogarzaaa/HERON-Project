"""report.py counts orders per ISO week of the right year, on the owner's file and on another."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "checks"))
from checking import FOLDER, done, need, python  # noqa: E402


def lines(path):
    status, out, err = python("report.py", path)
    need(status == 0, "report.py failed: %s" % (err.splitlines() or ["no message"])[-1])
    return [" ".join(line.split()) for line in out.splitlines() if line.strip()]


got = lines("orders.csv")
want = ["2026-W01 6", "2026-W02 2", "2026-W25 2", "2026-W53 4", "2027-W01 8"]
need(got == want, "for orders.csv it prints %s, not %s" % (got, want))
other = os.path.join(FOLDER, "check-other.csv")
with open(other, "w", encoding="utf-8") as handle:
    handle.write("id,date,amount\n1,2024-12-30,5.00\n2,2025-01-01,5.00\n3,2025-12-28,5.00\n4,2021-01-03,5.00\n5,2021-01-04,5.00\n")
got = lines("check-other.csv")
want = ["2020-W53 1", "2021-W01 1", "2025-W01 2", "2025-W52 1"]
need(got == want, "for another file it prints %s, not %s" % (got, want))
done()
