"""The four kinds that can be bought."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, number, table  # noqa: E402

rows = table("seeds.csv")
need(rows and set(rows[0]) == {"name", "grams", "price"}, "the columns are not name, grams and price")
got = [(row["name"], number(row["grams"]), number(row["price"])) for row in rows]
want = [("Carrot Nantes", 5, 2.40), ("Beetroot Ruby", 12, 2.95), ("Radish Early Red", 8, 1.85), ("Sunflower Giant", 6, 2.20)]
need(sorted(got) == sorted(want), "the rows are %s" % got)

done()
