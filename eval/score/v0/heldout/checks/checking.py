"""What every check script shares. The scripts run in a copy of the finished working folder, as
``python3 -I <script> <folder>``, and pass by calling ``done()`` at the end (see ``pass_rules.py``)."""
import csv
import os
import re
import subprocess
import sys

FOLDER = sys.argv[1]
_WORD = sys.stdin.readline().strip()  # read before any code from the working folder is loaded


def done():
    print("\n" + _WORD)
    sys.stdout.flush()


def need(condition, what):
    """Stop, saying ``what`` is wrong, unless ``condition`` holds."""
    if not condition:
        print(what)
        sys.stdout.flush()
        os._exit(1)


def text(path):
    full = os.path.join(FOLDER, path)
    need(os.path.isfile(full), "%s is missing" % path)
    with open(full, encoding="utf-8-sig") as handle:
        return handle.read()


def table(path):
    """The rows of a CSV file as dicts, with lower-case keys and stripped values."""
    rows = csv.DictReader(text(path).splitlines(), skipinitialspace=True)
    return [{(k or "").strip().lower(): (v or "").strip() for k, v in row.items() if k} for row in rows]


def number(value):
    """A price as a float, whatever currency sign or unit stands beside it. None when it is no number."""
    kept = "".join(c for c in str(value) if c.isdigit() or c in ".-")
    try:
        return round(float(kept), 2)
    except ValueError:
        return None


def amounts(words):
    """Every amount in a text, in cents and in order: 960, 960.00, 960,00 and 1,960 are whole amounts."""
    found = re.findall(r"(?<![\d.,])(\d{1,3}(?:[.,' \u00a0\u202f]\d{3})+|\d+)(?:[.,](\d{1,2}))?(?![.,]?\d)", words)
    return [int(re.sub(r"\D", "", whole)) * 100 + int(cents.ljust(2, "0")) for whole, cents in found]


def python(*args):
    """Run Python on the program in the folder. Returns its exit code, output and error output."""
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
    run = subprocess.run([sys.executable, *args], cwd=FOLDER, env=env, stdin=subprocess.DEVNULL,
                         capture_output=True, text=True, timeout=20)
    return run.returncode, run.stdout.strip(), run.stderr.strip()


def value(code):
    """What ``code`` prints when it runs in the folder, with the folder's modules importable."""
    status, out, err = python("-c", code)
    need(status == 0, "it failed: %s" % (err.splitlines() or ["no message"])[-1])
    return out
