"""One page with every round, to open in a browser. Standard library only, and the page loads nothing."""

import html

STYLE = """
:root { color-scheme: light dark; --ink: #1c2430; --quiet: #5d6775; --line: #dde2e8; --page: #fbfcfd; --bar: #2f6f8f; --range: #9cc3d6; --bad: #a4412f }
@media (prefers-color-scheme: dark) { :root { --ink: #e6eaef; --quiet: #9aa5b3; --line: #313a45; --page: #14181d; --bar: #6db3d3; --range: #345868; --bad: #e08a78 } }
body { font: 16px/1.5 system-ui, sans-serif; color: var(--ink); background: var(--page); max-width: 1000px; margin: 0 auto; padding: 32px 20px 64px }
h1 { font-size: 28px; margin: 0 0 4px } h2 { font-size: 19px; margin: 40px 0 8px } p { margin: 4px 0; color: var(--quiet); max-width: 70ch }
.wide { overflow-x: auto } table { border-collapse: collapse; width: 100%; font-variant-numeric: tabular-nums }
th, td { text-align: left; padding: 8px 14px 8px 0; border-bottom: 1px solid var(--line); vertical-align: top } th { font-weight: 600; font-size: 14px }
.number { text-align: right; white-space: nowrap } .big { font-size: 22px; font-weight: 600 } small, .quiet { color: var(--quiet) } .bad { color: var(--bad); font-weight: 600 }
svg { display: block; width: 160px; height: 14px } .track { fill: var(--line) } .range { fill: var(--range) } .mark { fill: var(--bar) }
"""


def text(value):
    return html.escape(str(value))


def name_of(result):
    """The version of Heron, with its commit where that is known."""
    heron = result["heron"]
    commit = heron["commit"][:7] if heron["commit"] != "unknown" else "build " + heron["binary_sha256"][:7]
    return "%s <small>%s%s</small>" % (text(heron["version"]), text(commit), ", with uncommitted changes" if heron["dirty"] else "")


def model_of(result):
    return text(result["model"]) + (" <small>token saver off</small>" if result["axiom"] == "off" else "")


def bar(low, mid, high):
    return ('<svg viewBox="0 0 100 10" preserveAspectRatio="none" aria-hidden="true"><rect class="track" y="4" width="100" height="2"/>'
            '<rect class="range" x="%.1f" y="2.5" width="%.1f" height="5"/><rect class="mark" x="%.1f" width="1.4" height="10"/></svg>'
            % (low, high - low, min(max(mid - 0.7, 0), 98.6)))


def number(value, pattern=",.0f"):
    return "–" if value is None else format(value, pattern)


def count(n, thing):
    return "%d %s%s" % (n, thing, "" if n == 1 else "s")


def score_rows(results, stats):
    rows = []
    for result in results:
        low, mid, high = stats.score(result)
        runs = [r for t in result["tasks"] for r in stats.runs_of(t)]
        points = "<span class=big>%.0f</span><br><small>%.0f to %.0f</small>" % (mid, low, high) if runs else "No score"
        cost = "$%.2f" % result["spent_usd"] if result["kind"] == "paid" else "–"
        rows.append("<tr><td>%s</td><td>%s</td><td>%s</td><td class=number>%s</td>"
                    "<td>%s<small>%s</small> %s</td><td class=number>%s</td><td class=number>%s s</td><td class=number>%s</td></tr>" % (
                        text(result["started"][:10]), name_of(result), model_of(result), points, bar(low, mid, high) if runs else "",
                        "%s, %s" % (count(len(result["tasks"]), "task"), count(len(runs), "run")),
                        "" if result["complete"] else "<span class=bad>Not complete</span>",
                        number(stats.median([r["all_tokens"] for r in runs])), number(stats.median([r["seconds"] for r in runs])), cost))
    return rows


def grid(results, stats, heads, cells):
    """A table with one column for each round. ``cells`` yields ``(label, [(passed, runs), ...])``."""
    lines = ["<div class=wide><table><tr><th>%s</th>%s</tr>" % (heads, "".join(
        "<th class=number>%s<br>%s</th>" % (name_of(r), model_of(r)) for r in results))]
    for label, counts in cells:
        lines.append("<tr><td>%s</td>%s</tr>" % (label, "".join(
            "<td class='number%s'>%s</td>" % (" bad" if passed * 2 < runs else "", "%d of %d" % (passed, runs) if runs else "–")
            for passed, runs in counts)))
    return "\n".join(lines) + "</table></div>"


def page(results, stats):
    """The page as HTML. Rounds with other tasks stand in tables of their own: they don't compare."""
    parts = ["<!doctype html><html lang=en><meta charset=utf-8><meta name=viewport content='width=device-width'><title>Heron's score</title>",
             "<style>%s</style><h1>Heron's score</h1>" % STYLE,
             "<p>The score is the share of runs, out of 100, in which Heron did the task right. The smaller numbers are the range that "
             "chance alone explains: two scores whose ranges overlap widely may be the same.</p>"]
    groups = {}
    for result in results:
        groups.setdefault((result["edition"], tuple(t["id"] for t in result["tasks"])), []).append(result)
    for (edition, ids), rounds in groups.items():
        same = sorted(rounds, key=lambda r: r["started"])
        if len(groups) > 1:
            parts.append("<h2>%s, edition %s</h2><p>Scores of other tasks or editions don't compare with these.</p>" % (count(len(ids), "task"), text(edition)))
        parts.append("<div class=wide><table><tr><th>Date</th><th>Heron</th><th>AI model</th><th class=number>Score</th><th></th>"
                     "<th class=number>Tokens a task</th><th class=number>Time a task</th><th class=number>Cost</th></tr>%s</table></div>"
                     % "\n".join(score_rows(same, stats)))
        areas = list(dict.fromkeys(t["area"] for r in same for t in r["tasks"]))
        parts.append("<h2>By area</h2>" + grid(same, stats, "Area", (
            (text(a), [stats.by_area(r).get(a, (0, 0)) for r in same]) for a in areas)))
        titles = {t["id"]: t["title"] for r in same for t in r["tasks"]}
        found = [{t["id"]: (stats.passes(t), len(stats.runs_of(t))) for t in r["tasks"]} for r in same]
        parts.append("<h2>By task</h2>" + grid(same, stats, "Task", (
            ("%s <small>%s</small>" % (text(title), text(tid)), [f.get(tid, (0, 0)) for f in found]) for tid, title in sorted(titles.items(), key=lambda i: i[0][1:]))))
    return "\n".join(parts) + "\n</html>\n"
