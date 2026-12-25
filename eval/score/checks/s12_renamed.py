"""The new name everywhere in docs, and nothing lost."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, text  # noqa: E402

for path, count in (("docs/README.md", 2), ("docs/setup.md", 3), ("docs/questions.md", 2)):
    lower = text(path).lower()
    need("bluebird" not in lower, "%s still says Bluebird" % path)
    need(lower.count("kingfisher") == count, "%s has the new name %d times, not %d" % (path, lower.count("kingfisher"), count))
need("choose a garden" in text("docs/setup.md"), "docs/setup.md lost some of its text")
need("(setup.md)" in text("docs/README.md"), "docs/README.md lost a link")
need("Ms Bluebird" in text("letter.txt"), "letter.txt is outside docs and was changed")

done()
