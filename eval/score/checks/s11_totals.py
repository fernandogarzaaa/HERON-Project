"""Each category's total, biggest first."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, number, table  # noqa: E402

rows = table("totals.csv")
need(rows and {"category", "total"} <= set(rows[0]), "the columns are not category and total")
got = [(row["category"].lower(), number(row["total"])) for row in rows if row["category"].lower() not in ("total", "sum")]
want = [("groceries", 257.75), ("home", 104.19), ("transport", 95.20), ("leisure", 93.45), ("health", 87.65)]
need(sorted(got) == sorted(want), "the totals are %s" % got)
need(got == want, "the biggest is not first")

done()
