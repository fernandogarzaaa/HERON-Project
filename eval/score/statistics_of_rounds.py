"""What a round's numbers can and can't show. Standard library only.

The same model does the same task differently each time, so two rounds of one version already differ.
``score`` gives the range chance alone explains, and ``verdict`` calls a change better or worse only when
chance would rarely produce it.
"""

import math

CHANCE = 0.05  # a difference this rare or rarer under chance alone counts as real


def runs_of(task):
    return [r for r in task["runs"] if r["outcome"] != "unmeasured"]


def passes(task):
    return sum(1 for r in runs_of(task) if r["outcome"] == "pass")


def score(result):
    """``(low, score, high)`` from 0 to 100: the share of runs that passed, with its 95% Wilson interval."""
    n = sum(len(runs_of(t)) for t in result["tasks"])
    if not n:
        return 0.0, 0.0, 100.0
    p = sum(passes(t) for t in result["tasks"]) / n
    z = 1.959964
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return 100 * max(0.0, centre - half), 100 * p, 100 * min(1.0, centre + half)


def by_area(result):
    """``{area: (passed, runs)}`` in the order the areas first appear."""
    areas = {}
    for task in result["tasks"]:
        passed, runs = areas.get(task["area"], (0, 0))
        areas[task["area"]] = (passed + passes(task), runs + len(runs_of(task)))
    return areas


def chance_of(differences):
    """How often chance alone gives a sum at least this far from 0, when each task's difference could as
    well have had the other sign. Exact: every combination of signs is counted."""
    sums = {0: 1}
    for d in differences:
        if d:
            new = {}
            for total, ways in sums.items():
                for signed in (total + d, total - d):
                    new[signed] = new.get(signed, 0) + ways
            sums = new
    seen = abs(sum(differences))
    return sum(ways for total, ways in sums.items() if abs(total) >= seen) / sum(sums.values())


def median(values):
    values = sorted(values)
    if not values:
        return None
    middle = len(values) // 2
    return values[middle] if len(values) % 2 else (values[middle - 1] + values[middle]) / 2


def compare(before, after):
    """The difference in points, how likely chance gives one as large, and the tasks that moved."""
    a, b = before["runs_per_task"], after["runs_per_task"]
    moved = []
    for old, new in zip(before["tasks"], after["tasks"]):
        moved.append((passes(new) * a - passes(old) * b, old, new))  # in units of 1/(a*b) of a task
    return {"points": score(after)[1] - score(before)[1], "chance": chance_of([m[0] for m in moved]),
            "better": [(o, n) for d, o, n in moved if d > 0], "worse": [(o, n) for d, o, n in moved if d < 0]}


def verdict(before, after):
    """The comparison in words."""
    c = compare(before, after)
    if c["chance"] < CHANCE:
        head = "BETTER" if c["points"] > 0 else "WORSE"
    else:
        head = "NO CLEAR DIFFERENCE"
    lines = ["%s: %.0f before, %.0f after (%+.1f points). Chance alone gives a difference this large in %s of cases." % (
        head, score(before)[1], score(after)[1], c["points"], share(c["chance"]))]
    for label, rows in (("Better at", c["better"]), ("Worse at", c["worse"])):
        for old, new in rows:
            lines.append("  %s %s %s: %d/%d, was %d/%d" % (label, new["id"], new["title"], passes(new), len(runs_of(new)), passes(old), len(runs_of(old))))
    for label, key, unit in (("Tokens a task", "all_tokens", ""), ("Seconds a task", "seconds", " s")):
        old, new = (median([r[key] for t in x["tasks"] for r in runs_of(t)]) for x in (before, after))
        if old and new:
            lines.append("  %s (median): %s%s, was %s%s (%+.0f%%)" % (label, format(new, ",.0f"), unit, format(old, ",.0f"), unit, 100 * (new - old) / old))
    return "\n".join(lines)


def share(chance):
    return "less than 1%" if chance < 0.01 else "%.0f%%" % (100 * chance)
