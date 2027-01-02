"""Heron Score v0: a fixed job set, held-out checks, a Wilson improve gate, and a dry-run cost estimate.

Data shapes
-----------
Job
    Agent-visible work. ``id``, ``title``, ``area``, ``prompt``, optional ``then``,
    ``fixture``, ``fixtures``, ``seed_sql``, ``approve``. No pass rule.
HeldOutKeys
    ``canary`` plus ``tasks[id].pass``. Lives in ``v0/heldout/``, mode 0700.
TaskSet
    Jobs joined to held-out checks. ``version`` is a hash of both sides.
PriorSummary
    Per-job token, dollar, and second totals from an earlier round. Numbers only.
BuildScore
    One round: commit, model, pass rate, Wilson bounds, cost per task, seconds per task, budget.
GateDecision
    Adopt only when the candidate Wilson lower bound beats the baseline at equal budget.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import stat

HERE = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.dirname(HERE)
REPO = os.path.dirname(EVAL)
V0 = os.path.join(HERE, "v0")
JOBS = os.path.join(V0, "jobs.json")
PRIOR = os.path.join(V0, "prior-summary.json")
HELDOUT = os.path.join(V0, "heldout")
KEYS = os.path.join(HELDOUT, "keys.json")
CHECKS = os.path.join(HELDOUT, "checks")

JOB_KEYS = {"id", "title", "area", "prompt", "then", "fixture", "fixtures", "seed_sql", "approve"}
Z95 = 1.959964
SUITE_SIZE = (20, 30)


class SuiteError(ValueError):
    """The v0 suite cannot be used as given."""


def wilson_interval(passes, n, z=Z95):
    """``(low, rate, high)`` as fractions of 1. Empty n gives ``(0, 0, 1)``."""
    if n <= 0:
        return 0.0, 0.0, 1.0
    p = passes / n
    centre = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return max(0.0, centre - half), p, min(1.0, centre + half)


def measured_runs(result):
    runs = []
    for task in result["tasks"]:
        runs.extend(r for r in task["runs"] if r.get("outcome") != "unmeasured")
    return runs


def build_score(result):
    """Pass rate, Wilson bounds, cost per task, and wall seconds per task for one round."""
    runs = measured_runs(result)
    n = len(runs)
    passes = sum(1 for r in runs if r.get("outcome") == "pass")
    low, rate, high = wilson_interval(passes, n)
    tasks = max(1, len(result["tasks"]))
    cost = float(result.get("spent_usd") or 0.0)
    seconds = sum(float(r.get("seconds") or 0.0) for r in runs)
    return {
        "commit": (result.get("heron") or {}).get("commit"),
        "model": result.get("model"),
        "task_set": result.get("task_set") or result.get("edition"),
        "passes": passes,
        "runs": n,
        "pass_rate": rate,
        "wilson_low": low,
        "wilson_high": high,
        "cost_usd": cost,
        "cost_per_task": cost / tasks,
        "seconds": seconds,
        "seconds_per_task": seconds / tasks,
        "budget": budget_of(result),
    }


def budget_of(result):
    """The spending cap recorded on a round, or None when the round has none."""
    if result.get("budget") is not None:
        return result["budget"]
    usd, tokens = result.get("limit_usd"), result.get("limit_tokens")
    if usd is None and tokens is None:
        return None
    return {"usd": usd, "tokens": tokens, "runs_per_task": result.get("runs_per_task")}


def gate(before, after):
    """Adopt ``after`` only when it beats ``before`` on the Wilson lower bound at equal budget."""
    left, right = build_score(before), build_score(after)
    decision = {
        "adopt": False,
        "reason": "",
        "baseline": left,
        "candidate": right,
    }
    if left["task_set"] != right["task_set"]:
        decision["reason"] = "the two rounds used different task sets"
        return decision
    if left["budget"] is None or right["budget"] is None:
        decision["reason"] = "each round needs a recorded budget"
        return decision
    if left["budget"] != right["budget"]:
        decision["reason"] = "the two rounds used different budgets"
        return decision
    if right["wilson_low"] > left["wilson_low"]:
        decision["adopt"] = True
        decision["reason"] = "the candidate Wilson lower bound is higher at equal budget"
        return decision
    decision["reason"] = "the candidate Wilson lower bound does not beat the baseline"
    return decision


def lock_heldout(folder=HELDOUT):
    """Make the held-out folder readable only by its owner."""
    if not os.path.isdir(folder):
        raise SuiteError("held-out folder is missing: %s" % folder)
    for root, dirs, files in os.walk(folder):
        os.chmod(root, 0o700)
        for name in files:
            os.chmod(os.path.join(root, name), 0o600)


def heldout_is_locked(folder=HELDOUT):
    if os.name == "nt" or not os.path.isdir(folder):
        return True
    for root, dirs, files in os.walk(folder):
        if stat.S_IMODE(os.stat(root).st_mode) & 0o077:
            return False
        for name in files:
            if stat.S_IMODE(os.stat(os.path.join(root, name)).st_mode) & 0o077:
                return False
    return True


def load_jobs(path=JOBS):
    with open(path, encoding="utf-8") as handle:
        doc = json.load(handle)
    jobs = doc["jobs"] if isinstance(doc, dict) else doc
    if not isinstance(jobs, list):
        raise SuiteError("jobs.json must hold a list of jobs")
    return jobs


def load_keys(path=KEYS):
    with open(path, encoding="utf-8") as handle:
        keys = json.load(handle)
    if not isinstance(keys, dict) or "canary" not in keys or "tasks" not in keys:
        raise SuiteError("held-out keys.json is missing canary or tasks")
    return keys


def load_prior(path=PRIOR):
    with open(path, encoding="utf-8") as handle:
        prior = json.load(handle)
    if not isinstance(prior, dict) or "tasks" not in prior:
        raise SuiteError("prior summary is missing tasks")
    return prior


def canary_of(keys=None):
    return (keys or load_keys())["canary"]


def leaks_in(text, canary=None):
    needle = canary if canary is not None else canary_of()
    return bool(needle) and needle in (text or "")


def visible_paths(jobs=None):
    """Files an improver may read. Held-out keys and checks stay off this list."""
    jobs = jobs if jobs is not None else load_jobs()
    paths = [JOBS, PRIOR, os.path.join(V0, "README.md")]
    for job in jobs:
        if job.get("fixture"):
            root = os.path.join(REPO, job["fixtures"], job["fixture"])
            paths.extend(_files_under(root))
    for folder in (os.path.join(EVAL, "fixtures", "web"), os.path.join(HERE, "web")):
        paths.extend(_files_under(folder))
    return [p for p in paths if os.path.isfile(p)]


def scan_leaks(texts=(), paths=None, canary=None):
    """Places where the held-out canary appears in agent-visible text or files."""
    needle = canary if canary is not None else canary_of()
    found = []
    for i, text in enumerate(texts):
        if leaks_in(text, needle):
            found.append("text[%d]" % i)
    for path in (paths if paths is not None else visible_paths()):
        try:
            with open(path, encoding="utf-8", errors="replace") as handle:
                body = handle.read()
        except OSError:
            continue
        if leaks_in(body, needle):
            found.append(path)
        if leaks_in(os.path.basename(path), needle):
            found.append(path + " (name)")
    return found


def jobs_hold_answers(jobs=None):
    """True when a job record still carries a pass rule."""
    for job in jobs if jobs is not None else load_jobs():
        if "pass" in job:
            return True
    return False


def suite_problems():
    problems = []
    try:
        lock_heldout()
        jobs = load_jobs()
        keys = load_keys()
    except (OSError, ValueError, SuiteError) as exc:
        return [str(exc)]
    ids = [j.get("id") for j in jobs]
    low, high = SUITE_SIZE
    if not (low <= len(jobs) <= high):
        problems.append("v0 needs %d to %d jobs, found %d" % (low, high, len(jobs)))
    if len(ids) != len(set(ids)):
        problems.append("job ids must be unique")
    if jobs_hold_answers(jobs):
        problems.append("jobs.json must not carry pass rules")
    missing = [i for i in ids if i not in keys["tasks"]]
    extra = [i for i in keys["tasks"] if i not in ids]
    if missing:
        problems.append("held-out checks missing for: %s" % ", ".join(missing))
    if extra:
        problems.append("held-out checks for unknown jobs: %s" % ", ".join(extra))
    for job in jobs:
        keys_found = set(job) - JOB_KEYS
        needed = JOB_KEYS - {"then"}
        if keys_found or needed - set(job):
            problems.append("%s: unknown or missing keys" % job.get("id"))
        if job.get("fixture") and not os.path.isdir(os.path.join(REPO, job["fixtures"], job["fixture"], "work")):
            problems.append("%s: fixture folder is missing" % job["id"])
        rule = (keys["tasks"].get(job["id"]) or {}).get("pass")
        if rule:
            for script in _scripts_in(rule):
                if not os.path.isfile(os.path.join(CHECKS, script)):
                    problems.append("%s: held-out check %s is missing" % (job["id"], script))
    leaks = scan_leaks(canary=keys["canary"])
    if leaks:
        problems.append("held-out canary appeared in agent-visible files: %s" % ", ".join(leaks))
    if not heldout_is_locked():
        problems.append("held-out folder is readable by group or others")
    try:
        prior = load_prior()
        missing_prior = [i for i in ids if i not in prior["tasks"]]
        if missing_prior:
            problems.append("prior summary missing jobs: %s" % ", ".join(missing_prior))
    except (OSError, ValueError, SuiteError) as exc:
        problems.append(str(exc))
    return problems


def task_set_version():
    """Hash of jobs, fixtures, pages, held-out keys, and held-out checks."""
    digest = hashlib.sha256()
    jobs = load_jobs()
    digest.update(json.dumps(jobs, sort_keys=True).encode("utf-8"))
    paths = [JOBS, KEYS, os.path.join(EVAL, "pass_rules.py")]
    paths += _files_under(CHECKS)
    for job in jobs:
        if job.get("fixture"):
            paths += _files_under(os.path.join(REPO, job["fixtures"], job["fixture"]))
    paths += _files_under(os.path.join(EVAL, "fixtures", "web"))
    paths += _files_under(os.path.join(HERE, "web"))
    for path in sorted(set(paths)):
        digest.update(os.path.relpath(path, REPO).replace(os.sep, "/").encode("utf-8"))
        digest.update(b"\0")
        with open(path, "rb") as handle:
            digest.update(handle.read())
        digest.update(b"\0")
    return digest.hexdigest()[:12]


def suite_tasks():
    """Jobs ready for the existing runner, with held-out checks attached in memory only."""
    lock_heldout()
    keys = load_keys()
    tasks = []
    for job in load_jobs():
        task = dict(job)
        task["fixtures"] = os.path.join(REPO, job["fixtures"])
        task["pass"] = keys["tasks"][job["id"]]["pass"]
        task["checks_dir"] = CHECKS
        task["canary"] = keys["canary"]
        tasks.append(task)
    return tasks


def estimate_from_prior(prior, runs, model=None):
    """Expected tokens, dollars, and seconds for a full v0 suite, scaled from the prior summary."""
    jobs = load_jobs()
    scale = runs / float(prior["runs_per_task"])
    prompt = cached = output = tokens = cost = seconds = 0.0
    missing = []
    for job in jobs:
        row = prior["tasks"].get(job["id"])
        if not row:
            missing.append(job["id"])
            continue
        prompt += row["prompt_tokens"] * scale
        cached += row["cached_tokens"] * scale
        output += row["output_tokens"] * scale
        tokens += row["all_tokens"] * scale
        cost += row["cost_usd"] * scale
        seconds += row["seconds"] * scale
    if missing:
        raise SuiteError("prior summary has no numbers for: %s" % ", ".join(missing))
    n = len(jobs)
    kind = getattr(model, "kind", None) if model is not None else "paid"
    if kind != "paid":
        cost = None
    return {
        "jobs": n,
        "runs_per_task": runs,
        "prompt_tokens": int(round(prompt)),
        "cached_tokens": int(round(cached)),
        "output_tokens": int(round(output)),
        "tokens": int(round(tokens)),
        "cost_usd": None if cost is None else round(cost, 4),
        "seconds": round(seconds, 1),
        "seconds_per_task": round(seconds / n, 2),
        "tokens_per_task": int(round(tokens / n)),
        "cost_per_task": None if cost is None else round(cost / n, 4),
        "source": prior.get("source"),
        "model": getattr(model, "spec", None) or prior.get("model"),
    }


def format_estimate(est):
    lines = [
        "dry-run estimate for %s, %d jobs, %d runs each (from %s)" % (
            est["model"], est["jobs"], est["runs_per_task"], est["source"]),
        "tokens: %s (%s per task)" % (format(est["tokens"], ","), format(est["tokens_per_task"], ",")),
        "  prompt %s, cached %s, output %s" % (
            format(est["prompt_tokens"], ","), format(est["cached_tokens"], ","), format(est["output_tokens"], ",")),
    ]
    if est["cost_usd"] is None:
        lines.append("cost: not a paid model")
    else:
        lines.append("cost: $%.2f ($%.4f per task)" % (est["cost_usd"], est["cost_per_task"]))
    lines.append("wall time: %.1f s sequential (%.2f s per task)" % (est["seconds"], est["seconds_per_task"]))
    lines.append("No model was called. Wait for approval before a live run.")
    return "\n".join(lines)


def format_gate(decision):
    left, right = decision["baseline"], decision["candidate"]
    head = "ADOPT" if decision["adopt"] else "KEEP"
    return "\n".join([
        "%s: %s" % (head, decision["reason"]),
        "  baseline  %s  pass %.1f%%  Wilson low %.1f%%  $%.4f/task  %.2fs/task" % (
            left["commit"], 100 * left["pass_rate"], 100 * left["wilson_low"],
            left["cost_per_task"], left["seconds_per_task"]),
        "  candidate %s  pass %.1f%%  Wilson low %.1f%%  $%.4f/task  %.2fs/task" % (
            right["commit"], 100 * right["pass_rate"], 100 * right["wilson_low"],
            right["cost_per_task"], right["seconds_per_task"]),
    ])


def attach_round_fields(result, opts):
    """Record the v0 score fields on a finished or in-progress round."""
    score = build_score(result)
    result["suite"] = "v0"
    result["task_set"] = task_set_version()
    result["edition"] = result["task_set"]
    result["pass_rate"] = score["pass_rate"]
    result["wilson_low"] = score["wilson_low"]
    result["wilson_high"] = score["wilson_high"]
    result["cost_per_task"] = score["cost_per_task"]
    result["seconds_per_task"] = score["seconds_per_task"]
    result["budget"] = {
        "usd": getattr(opts, "limit_usd", None),
        "tokens": getattr(opts, "limit_tokens", None),
        "runs_per_task": result.get("runs_per_task"),
    }
    return result


def _files_under(folder):
    found = []
    if not os.path.isdir(folder):
        return found
    for root, dirs, files in os.walk(folder):
        dirs.sort()
        for name in sorted(files):
            found.append(os.path.join(root, name))
    return found


def _scripts_in(rule):
    key, body = next(iter(rule.items()))
    if key == "all":
        return [s for sub in body for s in _scripts_in(sub)]
    if key == "not":
        return _scripts_in(body)
    return [body["script"]] if key == "script_passes" else []
