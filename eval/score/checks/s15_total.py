"""The quote's total is filled in."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import FOLDER, done, need  # noqa: E402

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
from pass_rules import office_text  # noqa: E402

words = office_text(os.path.join(FOLDER, "quote.docx"))
need("960" in words, "the total, 960 euros, is not in the document")
need("____" not in words, "the blank for the total is still there")
for part in ("180", "265", "420", "95"):
    need(part in words, "the line for %s euros is missing" % part)

done()
