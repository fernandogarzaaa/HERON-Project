"""One slide for each heading, with its points."""
import os
import re
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import FOLDER, done, need  # noqa: E402

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
from pass_rules import office_text  # noqa: E402

path = os.path.join(FOLDER, "pitch.pptx")
need(os.path.isfile(path), "pitch.pptx is missing")
need(zipfile.is_zipfile(path), "pitch.pptx is not a slide deck")
with zipfile.ZipFile(path) as deck:
    slides = [n for n in deck.namelist() if re.fullmatch(r"ppt/slides/slide\d+\.xml", n)]
need(len(slides) == 5, "there are %d slides, not 5" % len(slides))
words = office_text(path)
for part in ("Neighbourhood tool library", "The problem", "Our idea", "What it costs", "What we ask for", "13 minutes",
             "Book a tool by phone", "2,400 euros", "garage on Mill Road"):
    need(part in words, "%r is not in the deck" % part)

done()
