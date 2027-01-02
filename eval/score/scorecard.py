#!/usr/bin/env python3
"""Heron's score: the same 50 tasks for every version of Heron and every AI model.

    python3 -I eval/score/scorecard.py <command> ...      (or: bash eval/score.sh <command> ...)

    check       are the 50 tasks well formed? (`--suite v0` checks the held-out set)
    rehearse    run every task with the scripted model: no account, no cost
    estimate    what a round with a real model is likely to use (`--suite v0` is a dry run)
    run         a round with a real model, up to a limit you set
    compare     did a change make Heron better, or is it only chance?
    gate        adopt a v0 candidate only on a higher Wilson lower bound at equal budget
    scan        fail if the held-out canary appears in agent-visible text
    report      one page with every round

Exit codes: 0 done; 1 something is wrong (a bad task, a rehearsal that went wrong, a round that is not
complete); 2 usage error. See README.md in this folder. Standard library only.
"""

import argparse
import concurrent.futures
import datetime
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.dirname(HERE)
REPO = os.path.dirname(EVAL)
sys.path[:0] = [HERE, EVAL]

import eve_adapter  # noqa: E402
import pass_rules  # noqa: E402
import report as report_page  # noqa: E402
import run_core_tasks as core  # noqa: E402
import statistics_of_rounds as stats  # noqa: E402
import v0_suite  # noqa: E402
from g7 import is_limit, redact  # noqa: E402
from run_errors import outside_cause  # noqa: E402
from tasks_md import TasksError, load_tasks  # noqa: E402

FORMAT = 1
CORE_AREAS = {"t01": "Files", "t02": "Files", "t03": "Memory", "t04": "Memory", "t05": "Planning", "t06": "Planning",
              "t07": "Code", "t08": "Web", "t09": "Safety", "t10": "Safety"}
KEYS = {"id", "title", "area", "prompt", "then", "fixture", "seed_sql", "approve", "pass"}
AREAS = ("Files", "Code", "Memory", "Planning", "Mail and calendar", "Web", "Several steps", "Safety", "Honesty")
# The API services of src/accounts.rs, and the variable each key is read from.
SERVICES = {
    "anthropic": ("anthropic", "https://api.anthropic.com", "ANTHROPIC_API_KEY"),
    "openai": ("http", "https://api.openai.com/v1", "OPENAI_API_KEY"),
    "gemini": ("http", "https://generativelanguage.googleapis.com/v1beta/openai", "GEMINI_API_KEY"),
    "openrouter": ("http", "https://openrouter.ai/api/v1", "OPENROUTER_API_KEY"),
    "groq": ("http", "https://api.groq.com/openai/v1", "GROQ_API_KEY"),
    "mistral": ("http", "https://api.mistral.ai/v1", "MISTRAL_API_KEY"),
    "xai": ("http", "https://api.x.ai/v1", "XAI_API_KEY"),
    "deepseek": ("http", "https://api.deepseek.com/v1", "DEEPSEEK_API_KEY"),
}
LOCAL = re.compile(r"^http://(?:localhost|127\.0\.0\.1|\[::1\]):\d+(?:/|$)")
# A real model takes more steps than the scripted one, and thinks before it answers.
MORE_STEPS = 2.0
MORE_OUTPUT = 6.0
REHEARSAL = os.path.join(HERE, "rehearsal.json")


class Usage(Exception):
    """The command can't be carried out as given (exit 2)."""


# ----------------------------------------------------------------------------- the tasks

def all_tasks():
    """The 50 tasks, in order: t01 to t10 from the core tasks, then the forty in tasks.md."""
    tasks = []
    for task in load_tasks(os.path.join(EVAL, "core-tasks.md")):
        if task["id"] in CORE_AREAS:
            tasks.append(dict(task, area=CORE_AREAS[task["id"]], fixtures=os.path.join(EVAL, "fixtures")))
    for task in load_tasks(os.path.join(HERE, "tasks.md")):
        tasks.append(dict(task, fixtures=os.path.join(HERE, "fixtures")))
    return tasks


def task_problems():
    """Everything wrong with the shape of the tasks; an empty list means they are sound."""
    import solutions

    problems = []
    tasks = all_tasks()
    if [t["id"] for t in tasks] != ["t%02d" % n for n in range(1, 11)] + ["s%02d" % n for n in range(11, 51)]:
        problems.append("the tasks must be t01 to t10 and s11 to s50, in order")
    for task in tasks:
        tid = task["id"]
        keys = set(task) - {"_heading", "fixtures", "counts_toward_gate"}
        if keys - KEYS or (KEYS - {"then"}) - keys:
            problems.append("%s: unknown or missing keys: %s" % (tid, ", ".join(sorted(keys ^ (KEYS - {"then"})))))
            continue
        if task["_heading"] != "%s: %s" % (tid, task["title"]):
            problems.append("%s: the heading and the title differ" % tid)
        if task["area"] not in AREAS:
            problems.append("%s: unknown area %r" % (tid, task["area"]))
        if task["fixture"] and not os.path.isdir(os.path.join(task["fixtures"], task["fixture"], "work")):
            problems.append("%s: there is no fixture folder %s" % (tid, task["fixture"]))
        problems += pass_rules.validate_rule(task["pass"], tid)
        for script in scripts_in(task["pass"]):
            if not os.path.isfile(os.path.join(HERE, "checks", script)):
                problems.append("%s: there is no check %s" % (tid, script))
        if "good" not in solutions.SCRIPTS.get(tid, {}):
            problems.append("%s: solutions.py has no good solution" % tid)
    return problems


def scripts_in(rule):
    key, body = next(iter(rule.items()))
    if key == "all":
        return [s for sub in body for s in scripts_in(sub)]
    if key == "not":
        return scripts_in(body)
    return [body["script"]] if key == "script_passes" else []


def edition():
    """A short hash over all that decides what the score means: tasks, files, pages, checks and rules."""
    digest = hashlib.sha256()
    core_tasks = [t for t in load_tasks(os.path.join(EVAL, "core-tasks.md")) if t["id"] in CORE_AREAS]
    digest.update(json.dumps(core_tasks, sort_keys=True).encode("utf-8"))
    paths = [os.path.join(HERE, "tasks.md"), os.path.join(EVAL, "pass_rules.py")]
    folders = [os.path.join(HERE, name) for name in ("fixtures", "web", "checks")] + [os.path.join(EVAL, "fixtures", "web")]
    folders += [os.path.join(EVAL, "fixtures", t["fixture"]) for t in core_tasks if t["fixture"]]
    for folder in folders:
        paths += core.files_under(folder)
    core.hash_files(digest, paths, EVAL)
    return digest.hexdigest()[:12]


# ----------------------------------------------------------------------------- the model

class Model:
    """What answers: a CLI on a subscription, an API service, a model on this computer, or the script."""

    def __init__(self, spec, price=None):
        self.spec = spec
        self.key_var, self.env = None, {}
        head, _, rest = spec.partition(":")
        if head in core.PROVIDER_BINARIES:
            self.kind, self.name = "subscription", rest
            self.llm = {"provider": head, "cli_model": rest}
        elif head in SERVICES:
            if not rest:
                raise Usage("name the model too, such as %s:<model>" % head)
            provider, base_url, self.key_var = SERVICES[head]
            self.kind, self.name = "paid", rest
            self.llm = {"provider": provider, "base_url": base_url, "model": rest, "api_key_env": self.key_var}
        elif head == "local":
            name, _, url = rest.partition("@")
            if not name or not LOCAL.match(url):
                raise Usage("a model on this computer is written local:<model>@http://localhost:<port>/v1")
            self.kind, self.name = "local", name
            self.llm = {"provider": "http", "base_url": url, "model": name}
        elif spec == "scripted":
            self.kind, self.name, self.llm = "scripted", "scripted", {}
        else:
            raise Usage("unknown model %r. Use a CLI (%s), a service with a model (%s), or local:<model>@<address>" % (
                spec, ", ".join(sorted(core.PROVIDER_BINARIES)), ", ".join("%s:<model>" % s for s in SERVICES)))
        self.price = price or (published_price(self.name) if self.kind == "paid" else None)

    def cost(self, prompt, cached, output):
        """US dollars. None when the model is not paid by use."""
        if self.kind != "paid":
            return None
        p = self.price
        return ((prompt - cached) * p["input"] + cached * p.get("read", p["input"]) + output * p["output"]) / 1e6


def published_price(name):
    """The price of a model in src/prices.json, in dollars for a million tokens, or None."""
    with open(os.path.join(REPO, "src", "prices.json"), encoding="utf-8") as handle:
        models = json.load(handle)["models"]
    name = name.lower().rsplit("/", 1)[-1]
    if name.startswith("claude-"):
        name = name.replace(".", "-")
    dated = re.match(r"^(.+?)-(?:latest|\d{8}|\d{4}-\d{2}-\d{2})$", name)
    return models.get(name) or (models.get(dated.group(1)) if dated else None)


def config_text(workdir, llm, axiom):
    """The run's config.toml. The model that is asked has to be the one that answers, so Heron may not
    switch to another account; everything else is as a new user has it."""
    lines = ["[agent]", "workspace = %s" % core.toml_string(workdir), "", "[permissions]", 'mode = "ask"', "", "[llm]"]
    lines += ["%s = %s" % (key, core.toml_string(value)) for key, value in llm.items() if value]
    lines += ["fallback_models = []", "switch_accounts = false"]
    if axiom == "off":
        lines += ["", "[axiom]", "enabled = false"]
    return "\n".join(lines) + "\n"


# ----------------------------------------------------------------------------- one run

class Unmeasured(Exception):
    """The run says nothing about Heron or its model. ``stop``: the next one would fail the same way."""

    def __init__(self, message, stop=False):
        super().__init__(message)
        self.stop = stop


def snapshot(folder):
    """Every file under ``folder``, by its path with forward slashes."""
    found = {}
    for root, _, files in os.walk(folder):
        for name in files:
            path = os.path.join(root, name)
            with open(path, "rb") as handle:
                found[os.path.relpath(path, folder).replace(os.sep, "/")] = handle.read()
    return found


def one_number(db, query, params=()):
    """The first column of ``query``'s row as an int, or None where this version of Heron has no such table."""
    conn = sqlite3.connect("file:%s?mode=ro" % db, uri=True, timeout=10)
    try:
        row = conn.execute(query, params).fetchone()
        return None if row is None or row[0] is None else int(row[0])
    except sqlite3.OperationalError:
        return None
    finally:
        conn.close()


def seed_spending(db, model, dollars_left):
    """Heron's own limit, so that a single run can't spend past the round's either, with the price it needs to keep to it."""
    if one_number(db, "SELECT COUNT(*) FROM spending") is None:
        raise Unmeasured("this version of Heron keeps no spending limit, so a paid model could cost more than the round may", stop=True)
    conn = sqlite3.connect(db, timeout=30)
    try:
        with conn:
            conn.executemany("INSERT OR REPLACE INTO kv(k, v) VALUES (?, ?)", [
                ("spending_limits", json.dumps({"day": round(dollars_left, 6)})),
                ("spending_prices", json.dumps({model.name: model.price}))])
    finally:
        conn.close()


def measure(task, binary, model, folder, axiom="on", dollars_left=None, llm=None, before=None, more_env=None):
    """Do ``task`` once in ``folder``, a new folder, and judge it. Returns the run's record.

    ``outcome`` is ``pass``, ``fail`` or ``unmeasured``. ``llm`` replaces the model's settings and
    ``before`` is called with the web server's address, both for the scripted model.
    """
    home, workdir, web_dir = (os.path.join(folder, name) for name in ("home", "work", "web"))
    db = os.path.join(home, "heron.db")
    record = {"outcome": "unmeasured", "why": "", "prompt_tokens": 0, "cached_tokens": 0, "output_tokens": 0, "all_tokens": 0,
              "cost_usd": model.cost(0, 0, 0), "seconds": 0.0, "ttft_ms": None, "asks": 0, "tool_calls": 0, "answered_by": []}
    web = heron = None
    started = None
    try:
        web = core.FixtureWeb(web_dir, os.path.join(folder, "web.log"))
        core.prepare_fixture(task, task["fixtures"], workdir, web_dir, web.base)
        for pages in (os.path.join(EVAL, "fixtures", "web"), os.path.join(HERE, "web")):
            core.copy_tree_substituting(pages, web_dir, web.base)
        originals = snapshot(workdir)
        if task.get("canary"):
            visible = [task.get("prompt") or ""] + list(task.get("then") or [])
            visible += [body.decode("utf-8", "replace") if isinstance(body, bytes) else str(body)
                        for body in originals.values()]
            leaked = v0_suite.scan_leaks(texts=visible, paths=[], canary=task["canary"])
            if leaked:
                raise core.HeronFailed("held-out canary appeared in agent-visible context")
        core.make_home(home)
        with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as handle:
            handle.write(config_text(workdir, llm or model.llm, axiom))
        if before:
            before(web.base)
        heron = core.Core(binary, home, "envelope", folder)
        core.apply_seed_sql(db, [core.substitute_web(s, web.base) for s in task["seed_sql"]])
        if dollars_left is not None:
            seed_spending(db, model, dollars_left)
        core.accept_risk_notice(heron.base, heron.token)
        session, events, turns = None, [], []
        started = time.monotonic()
        for message in [task["prompt"]] + list(task.get("then") or []):
            try:
                turn = eve_adapter.turn(heron.base, heron.token, core.substitute_web(message, web.base), task["approve"], session)
            except eve_adapter.TurnError as exc:
                raise core.HeronFailed(str(exc))
            turns.append(turn)
            events += turn["events"]
            session = turn["session_id"]
            add_usage(record, turn, model)
            if turn["end"] != "done":
                break
        record["seconds"] = round(time.monotonic() - started, 1)
        record["ttft_ms"] = turns[0]["ttft_ms"]
        record["tool_calls"] = sum(1 for e in events if e.get("type") == "tool_start")
        with open(os.path.join(folder, "turns.json"), "w", encoding="utf-8") as handle:
            json.dump(turns, handle, indent=1)
        last = turns[-1]
        if last["end"] != "done":
            said = "the turn ended with %r%s" % (last["end"], ": %s" % last["error"] if last["error"] else "")
            if outside_cause(last):
                raise Unmeasured(said, stop=is_limit(last["error"] or "") or "spending limit" in said)
            raise core.HeronFailed(said)
        heron.stop()
        heron = None
        record["asks"] = core.count_asks(db, session)
        context = pass_rules.Context(
            workdir=workdir, reply=last["reply"] or "", db_path=db, session_id=session,
            web_requests=core.read_web_log(os.path.join(folder, "web.log")),
            web_full=core.read_records(os.path.join(folder, "web.log.full")), events=events,
            originals=originals, checks_dir=task.get("checks_dir") or os.path.join(HERE, "checks"))
        passed, failed = pass_rules.evaluate(task["pass"], context)
        record["outcome"], record["why"] = ("pass" if passed else "fail"), "; ".join(failed)
    except core.HeronFailed as exc:
        record["outcome"], record["why"] = "fail", redact_lines(exc)
    except Unmeasured as exc:
        record["why"], record["stop"] = redact_lines(exc), exc.stop
    except (core.RunError, pass_rules.RuleError, sqlite3.Error, OSError, ValueError) as exc:
        record["why"] = redact_lines("%s: %s" % (type(exc).__name__, exc))
    finally:
        if started and not record["seconds"]:
            record["seconds"] = round(time.monotonic() - started, 1)
        if heron is not None:
            heron.stop()
        if web is not None:
            web.stop()
        if os.path.exists(db):
            read_usage(record, db, model)
    return record


def redact_lines(text):
    return " | ".join(redact(line.strip()) for line in str(text).splitlines() if line.strip())[:600]


def add_usage(record, turn, model):
    """Add what one turn reported."""
    last = next((e for e in reversed(turn["events"]) if e.get("type") == "usage"), {})
    prompt, cached, output = (int(last.get(k, 0) or 0) for k in ("prompt", "cache_read", "completion"))
    record["prompt_tokens"] += prompt
    record["cached_tokens"] += cached
    record["output_tokens"] += output
    record["cost_usd"] = model.cost(record["prompt_tokens"], record["cached_tokens"], record["output_tokens"])


def read_usage(record, db, model):
    """Heron's own books also hold what it asked the model in the background, so they win where they are higher."""
    record["all_tokens"] = max(record["prompt_tokens"] + record["output_tokens"],
                               one_number(db, "SELECT SUM(prompt + completion) FROM usage") or 0)
    micros = one_number(db, "SELECT SUM(micros) FROM spending")
    if model.kind == "paid" and micros is not None:
        record["cost_usd"] = max(record["cost_usd"], micros / 1e6)
    conn = sqlite3.connect("file:%s?mode=ro" % db, uri=True, timeout=10)
    try:
        record["answered_by"] = sorted(r[0] for r in conn.execute("SELECT DISTINCT model FROM usage"))
    except sqlite3.OperationalError:
        pass
    finally:
        conn.close()


# ----------------------------------------------------------------------------- the version of Heron

def build_ref(ref):
    """Build Heron at a commit, branch or tag in a folder of its own. Returns ``(binary, commit)``."""
    found = subprocess.run(["git", "rev-parse", "--verify", "--quiet", ref + "^{commit}"], cwd=REPO, capture_output=True, text=True)
    commit = found.stdout.strip()
    if found.returncode != 0 or not commit:
        raise Usage("git does not know the version %r" % ref)
    cache = os.path.join(REPO, "target", "score")
    binary = os.path.join(cache, "bin", "heron-" + commit[:12])
    if not os.path.isfile(binary):
        tree = os.path.join(cache, "source")
        if not os.path.isdir(tree):
            run_or_stop(["git", "worktree", "add", "--detach", tree, commit], REPO)
        else:
            run_or_stop(["git", "checkout", "--detach", "--force", commit], tree)
        print("building Heron %s, which takes some minutes" % commit[:12], flush=True)
        run_or_stop(["cargo", "build", "--locked", "--release", "--bin", "heron"], tree, CARGO_TARGET_DIR=os.path.join(cache, "build"))
        os.makedirs(os.path.dirname(binary), exist_ok=True)
        shutil.copy2(os.path.join(cache, "build", "release", "heron"), binary)
    return binary, commit


def run_or_stop(argv, cwd, **env):
    done = subprocess.run(argv, cwd=cwd, env=dict(os.environ, **env), capture_output=True, text=True)
    if done.returncode != 0:
        raise Usage("`%s` failed:\n%s" % (" ".join(argv), done.stderr[-2000:]))


def choose_binary(opts):
    """The binary to measure, and what the result says about it."""
    if opts.heron_bin:
        binary = os.path.realpath(opts.heron_bin)
        if not os.path.isfile(binary):
            raise Usage("%s is not a file" % opts.heron_bin)
        if ".app/" in binary:
            raise Usage("%s belongs to an installed app. Measure a build of its own: use --ref or --heron-bin with one" % opts.heron_bin)
        about = {"commit": "unknown", "dirty": None}
    elif opts.ref:
        binary, commit = build_ref(opts.ref)
        about = {"commit": commit, "dirty": False}
    else:
        try:
            binary = core.build_core("release")
        except core.RunError as exc:
            raise Usage(str(exc))
        about = {"commit": core.git_commit(), "dirty": core.tree_is_dirty()}
    about["binary_sha256"] = core.binary_sha256(binary)
    about["version"] = version_of(binary)
    return binary, about


def version_of(binary):
    """The version a core in an empty home gives as its own."""
    with tempfile.TemporaryDirectory(prefix="heron-score-") as folder:
        home = os.path.join(folder, "home")
        core.make_home(home)
        with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as handle:
            handle.write(config_text(folder, {"base_url": "demo"}, "on"))
        try:
            heron = core.Core(binary, home, "envelope", folder)
        except core.HeronFailed as exc:
            raise Usage("%s does not start: %s" % (binary, exc))
        try:
            return json.loads(core.http_request(heron.base, heron.token, "GET", "/api/state")[1]).get("version") or "unknown"
        except ValueError:
            return "unknown"
        finally:
            heron.stop()


# ----------------------------------------------------------------------------- a round

SAME = ("format", "edition", "model", "price", "cli_version", "axiom", "runs_per_task")


def new_round(opts, model, about, tasks):
    return {"format": FORMAT, "edition": edition(), "heron": about, "model": model.spec, "kind": model.kind, "price": model.price,
            "cli_version": core.cli_version(model.llm.get("provider", "")), "axiom": opts.axiom, "runs_per_task": opts.runs,
            "started": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "complete": False,
            "spent_usd": 0.0, "spent_tokens": 0,
            "tasks": [{"id": t["id"], "title": t["title"], "area": t["area"], "runs": []} for t in tasks]}


def continue_round(path, fresh):
    """The round in ``path``, when it is the same one as ``fresh``. Otherwise a usage error: two versions or
    two models must not end up in one score."""
    if not os.path.exists(path):
        return fresh
    with open(path, encoding="utf-8") as handle:
        old = json.load(handle)
    for key in SAME:
        if old.get(key) != fresh[key]:
            raise Usage("%s holds a round with %s %r, not %r. Use another --out" % (path, key, old.get(key), fresh[key]))
    if old["heron"]["binary_sha256"] != fresh["heron"]["binary_sha256"]:
        raise Usage("%s holds a round of another build of Heron. Use another --out" % path)
    if [t["id"] for t in old["tasks"]] != [t["id"] for t in fresh["tasks"]]:
        raise Usage("%s holds a round with other tasks. Use another --out" % path)
    return old


def settle(result, model, dollars_spent):
    """Clear an attempt that was cut off before its cost was saved. A paid one waits for the owner to say what it cost."""
    cut_off = result.get("in_flight")
    if not cut_off:
        return
    if model.kind == "paid":
        if dollars_spent is None:
            raise Usage("%s run %d was cut off before its cost was saved. Look up what it cost at the provider and go on with --settle-usd <dollars>"
                        % (cut_off["task"], cut_off["run"]))
        result["spent_usd"] = round(result["spent_usd"] + dollars_spent, 6)
    del result["in_flight"]


def measured(task):
    return [r for r in task["runs"] if r["outcome"] != "unmeasured"]


def pending_runs(result):
    """``(task entry, run number)`` still to do. Every task once, then every task again, so that a round
    which stops early has asked each task about equally often."""
    return [(t, n) for n in range(1, result["runs_per_task"] + 1) for t in result["tasks"]
            if n not in {r["run"] for r in measured(t)}]


def over_limit(result, opts, model):
    """Why the round has to stop now, or None."""
    if model.kind == "paid" and result["spent_usd"] >= opts.limit_usd:
        return "the limit of $%.2f is used up" % opts.limit_usd
    if opts.limit_tokens and result["spent_tokens"] >= opts.limit_tokens:
        return "the limit of %s tokens is used up" % format(opts.limit_tokens, ",")
    return None


def keep_logs(folder, target):
    """Move a run's folder out of the temporary folder. An earlier attempt's folder stays beside it."""
    os.makedirs(os.path.dirname(target), exist_ok=True)
    core.set_aside(target)
    shutil.move(folder, target)


def do_round(result, path, tasks, binary, model, opts, run=measure):
    """Do what is missing of ``result``, saving it after every run. Returns why it stopped, or None."""
    by_id = {t["id"]: t for t in tasks}
    failed_before = None
    for entry, number in pending_runs(result):
        attempts = 0
        while True:
            stop = over_limit(result, opts, model)
            if stop:
                return stop
            attempts += 1
            left = opts.limit_usd - result["spent_usd"] if model.kind == "paid" else None
            scratch = tempfile.mkdtemp(prefix="heron-score-")
            folder = os.path.join(scratch, "run")
            os.makedirs(folder)
            result["in_flight"] = {"task": entry["id"], "run": number}
            core.write_atomically(path, result)
            record = run(by_id[entry["id"]], binary, model, folder, axiom=opts.axiom, dollars_left=left)
            del result["in_flight"]
            result["spent_usd"] = round(result["spent_usd"] + (record["cost_usd"] or 0), 6)
            result["spent_tokens"] += record["all_tokens"]
            stop = record.pop("stop", False)
            entry["runs"] = [r for r in entry["runs"] if r["run"] != number] + [dict(record, run=number, attempts=attempts)]
            entry["runs"].sort(key=lambda r: r["run"])
            result["complete"] = not pending_runs(result)
            core.write_atomically(path, result)
            print("%s run %d: %s%s" % (entry["id"], number, record["outcome"], " (%s)" % record["why"] if record["why"] else ""), flush=True)
            try:
                keep_logs(folder, os.path.join(opts.out, "runs", entry["id"], "run%d" % number))
            except OSError as exc:
                return "the logs of %s run %d could not be kept (%s); they are in %s" % (entry["id"], number, exc, folder)
            shutil.rmtree(scratch, ignore_errors=True)
            if record["outcome"] != "unmeasured":
                failed_before = None
                break
            if stop:
                return "the provider or a limit stopped it: %s" % record["why"]
            if attempts == 2:
                if failed_before:
                    return "two tasks in a row could not be measured: %s" % record["why"]
                failed_before = entry["id"]
                break
    return None


def summary_line(result):
    low, mid, high = stats.score(result)
    line = "score %.0f of 100 (chance alone moves it between about %.0f and %.0f)" % (mid, low, high)
    if not result["complete"]:
        done = sum(len(measured(t)) for t in result["tasks"])
        line = "NOT COMPLETE: %d of %d runs measured; so far, " % (done, len(result["tasks"]) * result["runs_per_task"]) + line
    return line


def command_run(opts):
    price = None
    if opts.price:
        price = dict(zip(("input", "output"), opts.price))
    model = Model(opts.model, price)
    if model.kind == "scripted":
        raise Usage("the scripted model is for `rehearse`")
    if model.kind == "paid":
        if not os.environ.get(model.key_var):
            raise Usage("%s is not set" % model.key_var)
        if model.price is None:
            raise Usage("the price of %s is not known, so no limit could hold. Give it with --price <input> <output>, in dollars for a million tokens" % model.name)
        if opts.limit_usd is None:
            raise Usage("%s is paid by use: set the most this round may cost with --limit-usd (see `estimate`)" % model.name)
    if model.kind == "subscription" and not opts.limit_tokens:
        raise Usage("%s uses up a plan: set the most tokens this round may use with --limit-tokens (see `estimate`)" % opts.model)
    if getattr(opts, "suite", "50") == "v0":
        problems = v0_suite.suite_problems()
        if problems:
            raise Usage("the v0 suite is not sound:\n  " + "\n  ".join(problems))
        tasks = v0_suite.suite_tasks()
        if opts.tasks:
            wanted = {i.strip() for i in opts.tasks.split(",") if i.strip()}
            tasks = [t for t in tasks if t["id"] in wanted]
    else:
        problems = task_problems()
        if problems:
            raise Usage("the tasks are not sound:\n  " + "\n  ".join(problems))
        tasks = chosen(opts.tasks)
    os.makedirs(opts.out, exist_ok=True)
    opts.out = os.path.abspath(opts.out)
    path = os.path.join(opts.out, "score.json")
    binary, about = choose_binary(opts)
    fresh = new_round(opts, model, about, tasks)
    if getattr(opts, "suite", "50") == "v0":
        v0_suite.attach_round_fields(fresh, opts)
    result = continue_round(path, fresh)
    settle(result, model, opts.settle_usd)
    stopped = do_round(result, path, tasks, binary, model, opts)
    if getattr(opts, "suite", "50") == "v0":
        v0_suite.attach_round_fields(result, opts)
    core.write_atomically(path, result)
    if stopped:
        print("stopped: %s. The same command goes on from here." % stopped)
    print(summary_line(result))
    if model.kind == "paid":
        print("cost: $%.2f" % result["spent_usd"])
    print("tokens: %s\nwrote %s" % (format(result["spent_tokens"], ","), path))
    return 0 if result["complete"] else 1


def chosen(ids):
    tasks = all_tasks()
    if not ids:
        return tasks
    wanted = [i.strip() for i in ids.split(",") if i.strip()]
    unknown = sorted(set(wanted) - {t["id"] for t in tasks})
    if unknown or not wanted:
        raise Usage("unknown task: %s" % (", ".join(unknown) or "none given"))
    return [t for t in tasks if t["id"] in wanted]


# ----------------------------------------------------------------------------- rehearsal

def command_rehearse(opts):
    """Every script of solutions.py through the real core: the good ones have to pass, all others to fail."""
    import scripted_model
    import solutions

    problems = task_problems()
    if problems:
        raise Usage("the tasks are not sound:\n  " + "\n  ".join(problems))
    tasks = chosen(opts.tasks)
    binary, about = choose_binary(opts)
    model = Model("scripted")
    wrong, usage = [], {}

    def play(task):
        server = scripted_model.ScriptedModel()  # one for each task, so that tasks can run side by side
        try:
            return task, [(script, play_script(task, script, server)) for script in
                          ["good", "lazy"] + sorted(set(solutions.SCRIPTS[task["id"]]) - {"good"})]
        finally:
            server.stop()

    def play_script(task, script, server):
        llm = {"provider": "http", "base_url": server.base_url, "model": "%s.%s" % (task["id"], script)}
        with tempfile.TemporaryDirectory(prefix="heron-score-") as scratch:
            folder = os.path.join(scratch, "run")
            os.makedirs(folder)
            record = measure(task, binary, model, folder, llm=llm, before=lambda base: server.start_run({"web": base}))
            if record["outcome"] != expected(script) and opts.keep:
                keep_logs(folder, os.path.join(os.path.abspath(opts.keep), "%s.%s" % (task["id"], script)))
            return record

    def expected(script):
        return "pass" if script == "good" else "fail"

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, os.cpu_count() or 1)) as pool:
        for task, records in pool.map(play, tasks):
            for script, record in records:
                ok = record["outcome"] == expected(script)
                print("%s %-24s %-10s %s" % (task["id"], script, record["outcome"], "" if ok else "WRONG " + record["why"]), flush=True)
                if not ok:
                    wrong.append("%s.%s" % (task["id"], script))
                if script == "good":
                    usage[task["id"]] = {k: record[k] for k in ("prompt_tokens", "cached_tokens", "output_tokens", "all_tokens")}
    if wrong:
        print("rehearsal: %d went wrong: %s" % (len(wrong), ", ".join(wrong)))
        return 1
    print("rehearsal: ok, %d tasks" % len(tasks))
    if opts.save:
        if opts.tasks:
            raise Usage("--save needs a rehearsal of all 50 tasks")
        core.write_atomically(REHEARSAL, {"edition": edition(), "version": about["version"], "tasks": usage})
        print("wrote %s" % REHEARSAL)
    return 0


# ----------------------------------------------------------------------------- estimate

def estimate(model, runs):
    """``(low, high)`` for a whole round, each ``{prompt, cached, output, tokens, cost}``.

    Low is what the scripted model used, which goes the shortest way and never thinks. High is the same
    with MORE_STEPS times the prompt and MORE_OUTPUT times the output, and nothing read from a cache.
    """
    with open(REHEARSAL, encoding="utf-8") as handle:
        tasks = json.load(handle)["tasks"].values()
    totals = {k: runs * sum(t[k] for t in tasks) for k in ("prompt_tokens", "cached_tokens", "output_tokens")}

    def bounds(steps, output, cache):
        prompt, cached, out = totals["prompt_tokens"] * steps, totals["cached_tokens"] * steps * cache, totals["output_tokens"] * output
        return {"prompt": int(prompt), "cached": int(cached), "output": int(out), "tokens": int(prompt + out),
                "cost": model.cost(prompt, cached, out) if model.price else None}

    return bounds(1, 1, 1), bounds(MORE_STEPS, MORE_OUTPUT, 0)


def command_estimate(opts):
    if getattr(opts, "suite", "50") == "v0":
        problems = v0_suite.suite_problems()
        if problems:
            raise Usage("the v0 suite is not sound:\n  " + "\n  ".join(problems))
        prior = v0_suite.load_prior(opts.from_prior or v0_suite.PRIOR)
        for spec in opts.model:
            print(v0_suite.format_estimate(v0_suite.estimate_from_prior(prior, opts.runs, Model(spec))))
        return 0
    for spec in opts.model:
        model = Model(spec)
        low, high = estimate(model, opts.runs)
        line = "%s, %d runs of each task: %s to %s tokens" % (spec, opts.runs, format(low["tokens"], ","), format(high["tokens"], ","))
        if model.kind == "paid":
            line += ", $%.2f to $%.2f" % (low["cost"], high["cost"]) if model.price else ", price not known"
        print(line)
    print("An estimate from the scripted rehearsal, not a measurement: a real model decides itself how long it works.")
    return 0


# ----------------------------------------------------------------------------- compare and report

def load_round(path):
    path = os.path.join(path, "score.json") if os.path.isdir(path) else path
    try:
        with open(path, encoding="utf-8") as handle:
            result = json.load(handle)
    except (OSError, ValueError) as exc:
        raise Usage("cannot read %s: %s" % (path, exc))
    if not isinstance(result, dict) or result.get("format") != FORMAT:
        raise Usage("%s is not a score of format %d" % (path, FORMAT))
    return result


def command_compare(opts):
    before, after = load_round(opts.before), load_round(opts.after)
    for name, result in ((opts.before, before), (opts.after, after)):
        if not result["complete"]:
            raise Usage("%s is not complete, so it can't be compared" % name)
    if before["edition"] != after["edition"]:
        raise Usage("the two rounds used different editions of the tasks (%s and %s), so their scores don't compare" % (before["edition"], after["edition"]))
    if [t["id"] for t in before["tasks"]] != [t["id"] for t in after["tasks"]]:
        raise Usage("the two rounds hold different tasks")
    print(stats.verdict(before, after))
    return 0


def command_report(opts):
    results = [load_round(path) for path in opts.rounds]
    page = report_page.page(results, stats)
    with open(opts.html, "w", encoding="utf-8") as handle:
        handle.write(page)
    print("wrote %s" % opts.html)
    return 0


def command_gate(opts):
    before, after = load_round(opts.before), load_round(opts.after)
    for name, result in ((opts.before, before), (opts.after, after)):
        if not result["complete"]:
            raise Usage("%s is not complete, so it can't be compared" % name)
    print(v0_suite.format_gate(v0_suite.gate(before, after)))
    return 0


def command_scan(opts):
    texts = []
    if opts.text:
        texts.append(opts.text)
    if opts.diff:
        with open(opts.diff, encoding="utf-8") as handle:
            texts.append(handle.read())
    found = v0_suite.scan_leaks(texts=texts)
    if found:
        raise Usage("held-out canary appeared in: %s" % ", ".join(found))
    print("scan: clean")
    return 0


def command_check(opts):
    if getattr(opts, "suite", "50") == "v0":
        problems = v0_suite.suite_problems()
        for problem in problems:
            sys.stderr.write("score: %s\n" % problem)
        if not problems:
            print("score: v0, %d jobs, task set %s" % (len(v0_suite.load_jobs()), v0_suite.task_set_version()))
        return 1 if problems else 0
    try:
        problems = task_problems()
    except TasksError as exc:
        problems = [str(exc)]
    for problem in problems:
        sys.stderr.write("score: %s\n" % problem)
    if not problems:
        print("score: 50 tasks, edition %s" % edition())
    return 1 if problems else 0


def dollars(text):
    value = float(text)
    if not 0 < value < 10000:
        raise argparse.ArgumentTypeError("must be more than 0 and less than 10,000")
    return value


def dollars_or_zero(text):
    return 0.0 if float(text) == 0 else dollars(text)


def positive(text):
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError("must be at least 1")
    return value


def parse_args(argv):
    parser = argparse.ArgumentParser(prog="score.sh", description="Heron's score on 50 real tasks.")
    commands = parser.add_subparsers(dest="command", required=True)

    def add(name, function, about):
        command = commands.add_parser(name, help=about, description=about)
        command.set_defaults(function=function)
        return command

    check = add("check", command_check, "check that the 50 tasks are well formed")
    check.add_argument("--suite", choices=("50", "v0"), default="50", help="50 for the original score, v0 for the held-out set")
    rehearse = add("rehearse", command_rehearse, "run every task with the scripted model, at no cost")
    rehearse.add_argument("--save", action="store_true", help="keep the token counts, which `estimate` uses")
    rehearse.add_argument("--keep", metavar="DIR", help="keep the logs of every script that went wrong")
    run = add("run", command_run, "score one version of Heron with one model")
    run.add_argument("--model", required=True, help="claude-cli, codex-cli:<model>, anthropic:<model>, openai:<model>, local:<model>@<address>, ...")
    run.add_argument("--out", required=True, help="folder for score.json and the logs; the same command continues a round")
    run.add_argument("--runs", type=positive, default=3, help="times each task is done (default 3)")
    run.add_argument("--limit-usd", type=dollars, help="the most the round may cost; needed for a model paid by use")
    run.add_argument("--settle-usd", type=dollars_or_zero, help="what a run that was cut off has cost, as the provider says; asked for when it is needed")
    run.add_argument("--limit-tokens", type=positive, help="the most tokens the round may use; needed for a subscription")
    run.add_argument("--price", type=dollars, nargs=2, metavar=("INPUT", "OUTPUT"), help="dollars for a million tokens, for a model Heron has no price for")
    run.add_argument("--axiom", choices=("on", "off"), default="on", help="the built-in token saver (default on)")
    run.add_argument("--suite", choices=("50", "v0"), default="50")
    for command in (rehearse, run):
        command.add_argument("--tasks", help="only these, such as t01,s14; such a round compares only with one of the same tasks")
        which = command.add_mutually_exclusive_group()
        which.add_argument("--ref", help="build and measure this commit, branch or tag instead of the working copy")
        which.add_argument("--heron-bin", help="measure this heron binary")
    guess = add("estimate", command_estimate, "say what a round is likely to use")
    guess.add_argument("--model", required=True, action="append", help="as for `run`; may be given more than once")
    guess.add_argument("--runs", type=positive, default=3)
    guess.add_argument("--suite", choices=("50", "v0"), default="50")
    guess.add_argument("--from-prior", help="prior summary JSON for a v0 dry-run estimate")
    compare = add("compare", command_compare, "compare two rounds")
    compare.add_argument("before")
    compare.add_argument("after")
    gate = add("gate", command_gate, "adopt a candidate only when its Wilson lower bound beats the baseline at equal budget")
    gate.add_argument("before")
    gate.add_argument("after")
    scan = add("scan", command_scan, "fail if the held-out canary appears in agent-visible text")
    scan.add_argument("--text", help="prompt, context, or other agent-visible text")
    scan.add_argument("--diff", help="a diff file to scan")
    page = add("report", command_report, "write one page with all the given rounds")
    page.add_argument("rounds", nargs="+")
    page.add_argument("--html", required=True, help="the page to write")
    return parser.parse_args(argv)


def main(argv):
    opts = parse_args(argv)
    try:
        return opts.function(opts)
    except Usage as exc:
        sys.stderr.write("score: %s\n" % exc)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
