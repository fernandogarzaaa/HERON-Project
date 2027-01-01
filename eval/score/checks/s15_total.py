"""The quote's total is filled in."""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import FOLDER, amounts, done, need  # noqa: E402

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
from pass_rules import office_text  # noqa: E402

words = office_text(os.path.join(FOLDER, "quote.docx"))
totals = [amounts(after)[:1] for after in re.split("total", words, flags=re.IGNORECASE)[1:]]
need([96000] in totals, "the total is not 960 euros")
need("____" not in words, "the blank for the total is still there")
for part in (180, 265, 420, 95):
    need(part * 100 in amounts(words), "the line for %d euros is missing" % part)

done()
