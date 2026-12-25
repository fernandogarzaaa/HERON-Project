"""Dark mode on, font size 14, all else as it was."""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, text  # noqa: E402

try:
    got = json.loads(text("settings.json"))
except ValueError as problem:
    got = None
    need(False, "settings.json is not JSON any more: %s" % problem)
want = {"version": 3, "appearance": {"dark_mode": True, "font": "Inter", "font_size": 14, "accent": "#2f6f8f"},
        "print": {"font_size": 11, "margins": [20, 20, 25, 25]}, "autosave_minutes": 5,
        "recent": ["garden.plan", "balcony.plan"]}
need(got == want, "the settings are %s" % json.dumps(got))

done()
