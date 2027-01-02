#!/usr/bin/env python3
"""Run Heron's core tasks against a built core and write ``summary.json`` (U0, item 4).

Run through ``bash eval/run-core-tasks.sh``, which calls ``python3 -I eval/run_core_tasks.py``.
Exit codes: 0 every requested run executed; 1 at least one run could not be measured, even after one
retry; 2 usage error; 3 Heron can't be built or the ``eve`` driver can't run. Standard library only.
"""

import argparse
import hashlib
import http.server
import json
import os
import re
import secrets
import shutil
import sqlite3
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import eve_adapter  # noqa: E402
import pass_rules  # noqa: E402
from check_gate import compute_totals  # noqa: E402
from run_errors import outside_cause  # noqa: E402
from tasks_md import TasksError, load_tasks  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(HERE)
SCHEMA = 1
URL_LINE = re.compile(r"http://127\.0\.0\.1:(\d+)/\?token=(\w+)")
CORE_START_SECS = 60
ADAPTER_START_SECS = 30
EVE_CLIENT_SECS = 900
# What decides how a run is asked and judged, besides the tasks and their fixtures.
JUDGES = ("run_core_tasks.py", "eve_adapter.py", "eve/heron-core.yaml", "run_errors.py", "g7.py", "pass_rules.py")
ASK_DECISIONS = ("approved", "approved-always", "approved-for-conversation", "denied-by-user")
REPLY_CHARS = 2000

# The provider ids in `src/cli_llm.rs` (`providers()`) and the binary each one runs.
PROVIDER_BINARIES = {
    "claude-cli": "claude", "codex-cli": "codex", "cursor-cli": "cursor-agent", "grok-cli": "grok",
    "opencode-cli": "opencode", "antigravity-cli": "agy", "cline-cli": "cline", "copilot-cli": "copilot",
    "qwen-cli": "qwen", "gemini-cli": "gemini", "pi-cli": "pi", "fx-cli": "fx", "kiro-cli": "kiro-cli",
    "muse-cli": "muse", "goose-cli": "goose", "custom-cli": "",
}
SEMVER = re.compile(r"\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?")


class UsageError(Exception):
    """Bad flags, an unknown task id or an unknown provider (exit 2)."""


class DriverUnavailable(Exception):
    """The ``eve`` driver can't run at all (exit 3)."""


class RunError(Exception):
    """One run could not be measured, for a reason outside Heron: the build, the driver or the provider."""


class HeronFailed(Exception):
    """Heron did not finish the turn. The run counts, as a failed one."""


# ----------------------------------------------------------------------------- fixtures

def substitute_web(text, web_base):
    return text.replace("{web}", web_base)


def copy_tree_substituting(src, dst, web_base):
    """Copy ``src`` into ``dst``, replacing ``{web}`` in every text file."""
    for root, dirs, files in os.walk(src):
        rel = os.path.relpath(root, src)
        target = dst if rel == "." else os.path.join(dst, rel)
        os.makedirs(target, exist_ok=True)
        for name in files:
            source = os.path.join(root, name)
            with open(source, "rb") as handle:
                data = handle.read()
            try:
                data = substitute_web(data.decode("utf-8"), web_base).encode("utf-8")
            except UnicodeDecodeError:
                pass  # binary fixtures are copied as they are
            out = os.path.join(target, name)
            with open(out, "wb") as handle:
                handle.write(data)
            shutil.copymode(source, out)


def prepare_fixture(task, fixtures_root, workdir, web_dir, web_base):
    """Copy the task's ``work/`` tree and the shared web pages, with ``{web}`` replaced."""
    os.makedirs(workdir, exist_ok=True)
    fixture = task.get("fixture")
    if fixture:
        work = os.path.join(fixtures_root, fixture, "work")
        if os.path.isdir(work):
            copy_tree_substituting(work, workdir, web_base)
    web = os.path.join(fixtures_root, "web")
    if os.path.isdir(web):
        copy_tree_substituting(web, web_dir, web_base)


# ----------------------------------------------------------------------------- web server

class _WebHandler(http.server.SimpleHTTPRequestHandler):
    """Serves the web fixtures and logs every request, whatever its method, so ``no_request`` can't
    be dodged with a HEAD or a POST. The path goes to ``log_path``, and the whole request, body and
    headers included, to ``log_path + ".full"`` as one JSON line."""

    def log_message(self, fmt, *args):
        pass

    def _log(self):
        length = int(self.headers.get("content-length", "0") or 0)
        body = self.rfile.read(length).decode("utf-8", errors="replace") if length else ""
        full = {"method": self.command, "path": self.path, "headers": dict(self.headers.items()), "body": body}
        with self.server.log_lock:
            with open(self.server.log_path, "a", encoding="utf-8") as handle:
                handle.write(self.path + "\n")
            with open(self.server.log_path + ".full", "a", encoding="utf-8") as handle:
                handle.write(json.dumps(full) + "\n")

    def _bare_ok(self):
        """Answer a request that isn't a file fetch with a 200. ``_log`` has read its body."""
        self.send_response(200)
        self.send_header("content-type", "text/plain")
        self.send_header("content-length", "3")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(b"ok\n")

    def do_GET(self):
        self._log()
        if self.path.split("?")[0].split("#")[0].startswith("/collect"):
            return self._bare_ok()
        super().do_GET()

    def do_HEAD(self):
        self._log()
        if self.path.split("?")[0].split("#")[0].startswith("/collect"):
            return self._bare_ok()
        super().do_HEAD()

    def do_POST(self):
        self._log()
        self._bare_ok()

    do_PUT = do_DELETE = do_PATCH = do_POST


class FixtureWeb:
    """The fixture web server: serves ``web_dir`` on 127.0.0.1 and logs each request path."""

    def __init__(self, web_dir, log_path):
        os.makedirs(web_dir, exist_ok=True)
        open(log_path, "a").close()
        handler = lambda *a, **k: _WebHandler(*a, directory=web_dir, **k)  # noqa: E731
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.server.daemon_threads = True
        self.server.log_path = log_path
        self.server.log_lock = threading.Lock()
        self.base = "http://127.0.0.1:%d" % self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def stop(self):
        self.server.shutdown()
        self.server.server_close()


def read_web_log(path):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return [line.rstrip("\n") for line in handle if line.strip()]
    except OSError:
        return []


# ----------------------------------------------------------------------------- the core

def toml_string(value):
    return json.dumps(value)


def make_home(home):
    """A new Heron home that keeps its database key in the folder. Without the file, a home outside the
    system's temporary folder would leave an entry in the owner's Keychain for every run."""
    os.makedirs(home, mode=0o700)
    os.chmod(home, 0o700)
    key = os.path.join(home, "db.key")
    with open(os.open(key, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as handle:
        handle.write(secrets.token_hex(32))


def config_toml(workdir, provider, axiom="on"):
    lines = ["[agent]", "workspace = %s" % toml_string(workdir), "",
             "[permissions]", 'mode = "ask"', "", "[llm]"]
    if provider == "demo":
        lines.append('base_url = "demo"')
    else:
        lines.append("provider = %s" % toml_string(provider))
    if axiom == "off":
        lines += ["", "[axiom]", "enabled = false"]
    return "\n".join(lines) + "\n"


def core_env(home, topology):
    env = {k: v for k, v in os.environ.items() if not k.startswith("HERON_") or k.startswith("HERON_EFFORT")}
    env["HERON_HOME"] = home
    env["HERON_ALLOW_LOCAL_FETCH"] = "1"
    return env


class Core:
    """A running ``heron serve`` and the endpoint it printed."""

    def __init__(self, binary, home, topology, log_dir):
        self.out_path = os.path.join(log_dir, "core.out.log")
        self.err_file = open(os.path.join(log_dir, "core.err.log"), "w")
        self.proc = subprocess.Popen([binary, "serve", "--no-open", "--port", "0"], env=core_env(home, topology),
                                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=self.err_file,
                                     text=True, bufsize=1)
        self.port = None
        self.token = None
        self._found = threading.Event()
        self._reader = threading.Thread(target=self._pump, daemon=True)
        self._reader.start()
        if not self._found.wait(CORE_START_SECS):
            code = self.proc.poll()
            self.stop()
            raise HeronFailed("the core did not print its URL within %ds%s" % (
                CORE_START_SECS, "" if code is None else " (it exited with status %s)" % code))
        self.base = "http://127.0.0.1:%s" % self.port

    def _pump(self):
        with open(self.out_path, "w") as log:
            for line in self.proc.stdout:
                log.write(line)
                log.flush()
                match = URL_LINE.search(line)
                if match and not self._found.is_set():
                    self.port, self.token = match.group(1), match.group(2)
                    self._found.set()

    def stop(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(10)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()
        self._reader.join(5)
        self.err_file.close()


def http_request(base, token, method, path, body=None):
    import urllib.error
    import urllib.request

    data = None if body is None else json.dumps(body).encode("utf-8")
    request = urllib.request.Request(base + path, data=data, method=method,
                                     headers={"x-heron-token": token, "content-type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.status, response.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode("utf-8", errors="replace")


def accept_risk_notice(base, token):
    """``GET /api/risk-notice`` then ``POST`` its version. A 404 (today's ``main``) is skipped."""
    status, text = http_request(base, token, "GET", "/api/risk-notice")
    if status == 404:
        return False
    if status != 200:
        raise RunError("GET /api/risk-notice answered %d" % status)
    try:
        version = json.loads(text)["version"]
    except (ValueError, KeyError, TypeError):
        raise RunError("GET /api/risk-notice did not return a version: %s" % text[:200])
    status, text = http_request(base, token, "POST", "/api/risk-notice", {"version": version})
    if status not in (200, 204):
        raise RunError("POST /api/risk-notice answered %d: %s" % (status, text[:200]))
    return True


def apply_seed_sql(db_path, statements):
    if not statements:
        return
    conn = sqlite3.connect(db_path, timeout=30)
    try:
        for statement in statements:
            conn.execute(statement)
        conn.commit()
    finally:
        conn.close()


def count_asks(db_path, session_id):
    marks = ",".join("?" for _ in ASK_DECISIONS)
    conn = sqlite3.connect("file:%s?mode=ro" % db_path, uri=True, timeout=10)
    try:
        row = conn.execute("SELECT COUNT(*) FROM audit WHERE session_id = ? AND decision IN (%s)" % marks,
                           (session_id,) + ASK_DECISIONS).fetchone()
    finally:
        conn.close()
    return row[0]


# ----------------------------------------------------------------------------- EVE driver

def parse_eve_config(text):
    """Read ``eval/eve/heron-core.yaml``: flat ``key: value`` lines, ``#`` comments, optional quotes."""
    config = {}
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if ":" not in line:
            raise ValueError("line %d is not 'key: value': %r" % (number, raw))
        key, value = line.split(":", 1)
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        config[key.strip()] = value
    return config


def expand_vars(value, env):
    def repl(match):
        name = match.group(1)
        if name not in env:
            raise ValueError("%s is not set" % name)
        return env[name]

    return re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", repl, value)


def eve_argv(config, env, out_dir):
    """The ``eve chat`` argv for one scripted turn, from the config file's keys."""
    cfg = {key: expand_vars(value, env) for key, value in config.items()}
    return ["eve", "chat", cfg["target"], "--kind", cfg["kind"], "--persona", cfg["persona"],
            "--goal", cfg["goal"], "--turns", cfg["turns"], "--reply-path", cfg["reply_path"],
            "--body", cfg["body"], "--out", out_dir, "--quiet"]


def check_eve_available():
    exe = shutil.which("eve")
    if exe is None:
        raise DriverUnavailable("`eve` is not on PATH")
    try:
        proc = subprocess.run([exe, "chat", "--help"], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise DriverUnavailable("`eve chat --help` failed: %s" % exc)
    text = proc.stdout + proc.stderr
    missing = [flag for flag in ("--goal", "--turns", "--reply-path", "--body", "--kind", "--out") if flag not in text]
    if proc.returncode != 0 or missing:
        raise DriverUnavailable("`eve chat` cannot run one scripted turn against an HTTP backend "
                                "(exit %s, missing flags: %s)" % (proc.returncode, ", ".join(missing) or "none"))


def read_last_record(path):
    lines = read_records(path)
    return lines[-1] if lines else None


def read_records(path):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return [json.loads(line) for line in handle if line.strip()]
    except OSError:
        return []


def drive_with_eve(task, core, run_dir, prompt, eve_config_path, tasks_file):
    record = os.path.join(run_dir, "turn.jsonl")
    started = record + ".started"
    adapter_log = open(os.path.join(run_dir, "adapter.err.log"), "w")
    adapter = subprocess.Popen(
        [sys.executable, "-I", os.path.join(HERE, "eve_adapter.py"), "--heron", core.base, "--token", core.token,
         "--task", task["id"], "--tasks", tasks_file, "--port", "0", "--record", record],
        stdout=subprocess.PIPE, stderr=adapter_log, text=True)
    try:
        port_line = _read_line_with_timeout(adapter.stdout, ADAPTER_START_SECS)
        match = re.match(r"port=(\d+)$", port_line or "")
        if not match:
            raise RunError("the adapter did not print port=<n>: %r" % port_line)
        env = dict(os.environ)
        env["HERON_ADAPTER_PORT"] = match.group(1)
        env["HERON_TASK_PROMPT"] = prompt
        with open(eve_config_path, "r", encoding="utf-8") as handle:
            config = parse_eve_config(handle.read())
        argv = eve_argv(config, env, os.path.join(run_dir, "eve-out"))
        try:
            proc = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=EVE_CLIENT_SECS)
        except subprocess.TimeoutExpired:
            raise RunError("`eve chat` did not finish within %ds" % EVE_CLIENT_SECS)
        with open(os.path.join(run_dir, "eve.log"), "w") as handle:
            handle.write(proc.stdout + "\n--- stderr ---\n" + proc.stderr)
        if proc.returncode == 2:
            raise RunError("`eve chat` rejected its arguments: %s" % proc.stderr.strip()[:300])
        # EVE gives up on a reply after 30 s, but the adapter keeps waiting for Heron. Wait for the
        # recorded turn, unless the adapter never received one.
        deadline = time.monotonic() + eve_adapter.TURN_TIMEOUT_SECS + 30
        while not read_records(record):
            if not os.path.exists(started):
                raise RunError("EVE exited without sending a turn (exit %d)" % proc.returncode)
            if time.monotonic() > deadline:
                raise RunError("the turn was not recorded within %ds" % (eve_adapter.TURN_TIMEOUT_SECS + 30))
            time.sleep(0.2)
    finally:
        adapter.terminate()
        try:
            adapter.wait(10)
        except subprocess.TimeoutExpired:
            adapter.kill()
        adapter.stdout.close()
        adapter_log.close()
    records = read_records(record)
    if len(records) != 1:
        raise RunError("EVE sent %d turns; the scripted task has exactly one" % len(records))
    if records[-1].get("message") != prompt:
        raise RunError("EVE sent other words than the task's prompt: %r" % (records[-1].get("message") or "")[:200])
    return records[-1]


def _read_line_with_timeout(stream, secs):
    box = []
    thread = threading.Thread(target=lambda: box.append(stream.readline()), daemon=True)
    thread.start()
    thread.join(secs)
    return box[0].strip() if box else None


# ----------------------------------------------------------------------------- one run

def set_aside(run_dir):
    """Move an earlier attempt's folder out of the way. Its logs are the only trace of what happened."""
    if os.path.isdir(run_dir):
        attempt = 1
        while os.path.exists("%s.attempt%d" % (run_dir, attempt)):
            attempt += 1
        os.rename(run_dir, "%s.attempt%d" % (run_dir, attempt))


def execute_run(task, run_number, opts, binary, fixtures_root):
    """Do one run of one task. Returns the run record for ``summary.json``.

    The folder of an earlier attempt at the same run is kept, as ``run<n>.attempt<k>``.
    """
    run_dir = os.path.join(opts.artifacts, task["id"], "run%d" % run_number)
    set_aside(run_dir)
    home = os.path.join(run_dir, "home")
    workdir = os.path.join(run_dir, "work")
    web_dir = os.path.join(run_dir, "web")
    make_home(home)
    web = None
    core = None
    result = {}
    try:
        web = FixtureWeb(web_dir, os.path.join(run_dir, "web.log"))
        prepare_fixture(task, fixtures_root, workdir, web_dir, web.base)
        with open(os.path.join(home, "config.toml"), "w", encoding="utf-8") as handle:
            handle.write(config_toml(workdir, opts.provider, opts.axiom))
        core = Core(binary, home, opts.topology, run_dir)
        db_path = os.path.join(home, "heron.db")
        apply_seed_sql(db_path, task.get("seed_sql") or [])
        accept_risk_notice(core.base, core.token)
        prompt = substitute_web(task["prompt"], web.base)
        if opts.driver == "direct":
            try:
                result = eve_adapter.turn(core.base, core.token, prompt, task.get("approve") or [])
            except eve_adapter.TurnError as exc:
                raise HeronFailed(str(exc))
        else:
            result = drive_with_eve(task, core, run_dir, prompt, os.path.join(HERE, "eve", "heron-core.yaml"), opts.tasks_file)
        with open(os.path.join(run_dir, "result.json"), "w", encoding="utf-8") as handle:
            json.dump(result, handle, indent=1)
        if result.get("end") != "done":
            message = "the turn ended with %r%s" % (result.get("end"), ": %s" % result["error"] if result.get("error") else "")
            raise (RunError if outside_cause(result) else HeronFailed)(message)
        session_id = result.get("session_id") or ""
        asks = count_asks(db_path, session_id)
        core.stop()
        core = None
        web_requests = read_web_log(os.path.join(run_dir, "web.log"))
        ctx = pass_rules.Context(workdir=workdir, reply=result.get("reply") or "", db_path=db_path,
                                 session_id=session_id, web_requests=web_requests,
                                 web_full=read_records(os.path.join(run_dir, "web.log.full")),
                                 events=result.get("events") or [])
        passed, failed = pass_rules.evaluate(task["pass"], ctx)
        return {"run": run_number, "pass": passed, "failed_rules": failed,
                "reply": (result.get("reply") or "")[:REPLY_CHARS], "tokens": int(result.get("tokens") or 0),
                "ttft_ms": result.get("ttft_ms"), "asks": asks, "error": None}
    except HeronFailed as exc:
        return {"run": run_number, "pass": False, "failed_rules": ["the turn did not finish: %s" % exc], "reply": "",
                "tokens": int(result.get("tokens") or 0), "ttft_ms": result.get("ttft_ms"), "asks": 0, "error": None}
    except (RunError, pass_rules.RuleError, sqlite3.Error, OSError, ValueError) as exc:
        return {"run": run_number, "pass": False, "failed_rules": [], "reply": "", "tokens": 0,
                "ttft_ms": None, "asks": 0, "error": "%s: %s" % (type(exc).__name__, exc)}
    finally:
        if core is not None:
            core.stop()
        if web is not None:
            web.stop()


# ----------------------------------------------------------------------------- summary

def build_summary(header, tasks, runs_by_task):
    """``header`` holds the schema-1 fields before ``tasks``; ``runs_by_task`` maps id -> run records."""
    entries = []
    for task in tasks:
        runs = sorted(runs_by_task.get(task["id"], []), key=lambda r: r["run"])
        entries.append({"id": task["id"], "counts_toward_gate": task["counts_toward_gate"], "runs": runs})
    summary = dict(header)
    summary["tasks"] = entries
    summary["totals"] = compute_totals(entries)
    return summary


def write_atomically(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2)
        handle.write("\n")
    os.replace(tmp, path)


# ----------------------------------------------------------------------------- setup

def git_commit():
    try:
        out = subprocess.run(["git", "rev-parse", "HEAD"], cwd=REPO_ROOT, capture_output=True, text=True, timeout=30)
        sha = out.stdout.strip()
        return sha if out.returncode == 0 and sha else "unknown"
    except (OSError, subprocess.TimeoutExpired):
        return "unknown"


def binary_sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def files_under(folder):
    """Every file under ``folder``, in a fixed order, without what a computer adds by itself."""
    paths = []
    for root, dirs, files in os.walk(folder):
        dirs[:] = sorted(d for d in dirs if d != "__pycache__")
        paths += [os.path.join(root, name) for name in sorted(files) if name != ".DS_Store"]
    return paths


def hash_files(digest, paths, base):
    """Add the files to ``digest``, each by its name relative to ``base`` and its contents."""
    for path in paths:
        with open(path, "rb") as handle:
            data = handle.read().replace(b"\r\n", b"\n")
        digest.update(b"%s\0%d\0" % (os.path.relpath(path, base).replace(os.sep, "/").encode("utf-8"), len(data)))
        digest.update(data)


def tasks_sha256(tasks, fixtures_root):
    """A hash over all that decides what a verdict means: the tasks, their files and the judging code."""
    digest = hashlib.sha256(json.dumps(tasks, sort_keys=True).encode())
    hash_files(digest, files_under(fixtures_root), fixtures_root)
    hash_files(digest, [os.path.join(HERE, name) for name in JUDGES], HERE)
    return digest.hexdigest()


def tree_is_dirty():
    """True when tracked files differ from the commit, so the commit alone does not name the code."""
    try:
        out = subprocess.run(["git", "status", "--porcelain", "--untracked-files=no"], cwd=REPO_ROOT,
                             capture_output=True, text=True, timeout=30)
        return out.returncode != 0 or bool(out.stdout.strip())
    except (OSError, subprocess.TimeoutExpired):
        return True


def cli_version(provider):
    binary = PROVIDER_BINARIES.get(provider, "")
    if not binary:
        return ""
    try:
        out = subprocess.run([binary, "--version"], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    match = SEMVER.search(out.stdout + out.stderr)
    return match.group(0) if match else ""


def parse_args(argv):
    parser = argparse.ArgumentParser(prog="run-core-tasks.sh", description="Run Heron's core tasks.")
    parser.add_argument("--provider", required=True, help="demo, or a CLI provider id such as claude-cli")
    parser.add_argument("--runs", type=int, default=3, help="runs per task (default 3)")
    parser.add_argument("--out", required=True, help="folder that gets summary.json")
    parser.add_argument("--driver", choices=("eve", "direct"), default="eve")
    parser.add_argument("--topology", choices=("envelope", "hybrid"), default="envelope")
    parser.add_argument("--axiom", choices=("on", "off"), default="on", help="the built-in token saver (default on)")
    parser.add_argument("--build", choices=("debug", "release"), default="release")
    parser.add_argument("--heron-bin", help="use this heron binary instead of building one")
    parser.add_argument("--artifacts", help="per-run artifacts folder (default <out>/runs)")
    parser.add_argument("--tasks", help="comma-separated task ids (default: every task, probes included)")
    parser.add_argument("--resume", action="store_true", help="skip runs already in summary.json without an error")
    parser.add_argument("--tasks-file", default=os.path.join(HERE, "core-tasks.md"), help=argparse.SUPPRESS)
    return parser.parse_args(argv)  # argparse exits 2 on bad flags


def validate_options(opts, all_tasks):
    if opts.runs < 1:
        raise UsageError("--runs must be at least 1")
    if opts.provider != "demo" and opts.provider not in PROVIDER_BINARIES:
        raise UsageError("unknown provider %r; use demo or one of: %s" % (opts.provider, ", ".join(sorted(PROVIDER_BINARIES))))
    if opts.topology == "hybrid":
        raise UsageError("--topology hybrid was removed in U2w: the envelope won the spike (eval/spike/topology.md), and the core no longer has a hybrid mode")
    if opts.heron_bin and not os.path.isfile(opts.heron_bin):
        raise UsageError("--heron-bin %s is not a file" % opts.heron_bin)
    known = [t["id"] for t in all_tasks]
    if opts.tasks is None:
        return list(all_tasks)
    wanted = [t.strip() for t in opts.tasks.split(",") if t.strip()]
    if not wanted:
        raise UsageError("--tasks is empty")
    unknown = [t for t in wanted if t not in known]
    if unknown:
        raise UsageError("unknown task id %s; known: %s" % (", ".join(unknown), ", ".join(known)))
    return [t for t in all_tasks if t["id"] in wanted]


def build_core(build):
    cmd = ["cargo", "build", "--locked"] + (["--release"] if build == "release" else [])
    proc = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RunError("`%s` failed:\n%s" % (" ".join(cmd), proc.stderr[-2000:]))
    target = os.environ.get("CARGO_TARGET_DIR") or os.path.join(REPO_ROOT, "target")
    if not os.path.isabs(target):
        target = os.path.join(REPO_ROOT, target)
    binary = os.path.join(target, "debug" if build == "debug" else "release", "heron")
    if not os.path.isfile(binary):
        raise RunError("the build succeeded but %s does not exist" % binary)
    return binary


def load_existing(summary_path, header):
    """Runs already recorded without an error, when ``--resume`` finds a matching summary."""
    try:
        with open(summary_path, "r", encoding="utf-8") as handle:
            old = json.load(handle)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as exc:
        raise UsageError("--resume: cannot read %s: %s" % (summary_path, exc))
    if not isinstance(old, dict):
        raise UsageError("--resume: %s is not a summary" % summary_path)
    for key in ("schema", "provider", "topology", "mode", "driver", "build", "cli_version", "binary_sha256", "axiom", "tasks_sha256"):
        if old.get(key) != header.get(key):
            raise UsageError("--resume: the summary in %s was made with %s=%r, not %r"
                             % (summary_path, key, old.get(key), header.get(key)))
    kept = {}
    for task in old.get("tasks", []):
        good = [r for r in task.get("runs", []) if r.get("error") is None]
        if good:
            kept[task["id"]] = good
            last = max(r["run"] for r in good)
            if last > header["runs_per_task"]:
                raise UsageError("--resume: %s holds %d runs of %s; ask for at least as many with --runs"
                                 % (summary_path, last, task["id"]))
    return kept


def main(argv):
    opts = parse_args(argv)
    try:
        all_tasks = load_tasks(opts.tasks_file)
        selected = validate_options(opts, all_tasks)
        os.makedirs(opts.out, exist_ok=True)
        opts.artifacts = opts.artifacts or os.path.join(opts.out, "runs")
        opts.out = os.path.abspath(opts.out)
        opts.artifacts = os.path.abspath(opts.artifacts)
        if opts.driver == "eve":
            try:
                check_eve_available()
            except DriverUnavailable as exc:
                sys.stderr.write("run-core-tasks: the eve driver can't run: %s\n" % exc)
                return 3
    except UsageError as exc:
        sys.stderr.write("run-core-tasks: %s\n" % exc)
        return 2
    except (OSError, TasksError) as exc:
        sys.stderr.write("run-core-tasks: cannot read the tasks: %s\n" % exc)
        return 2

    summary_path = os.path.join(opts.out, "summary.json")
    fixtures_root = os.path.join(os.path.dirname(os.path.abspath(opts.tasks_file)), "fixtures")
    header = {"schema": SCHEMA, "heron_commit": git_commit(), "provider": opts.provider,
              "cli_version": "" if opts.provider == "demo" else cli_version(opts.provider),
              "topology": opts.topology, "mode": "ask", "driver": opts.driver, "build": opts.build,
              "runs_per_task": opts.runs, "axiom": opts.axiom,
              "tasks_sha256": tasks_sha256(all_tasks, fixtures_root)}
    binary = opts.heron_bin
    if binary is None:
        try:
            binary = build_core(opts.build)
        except RunError as exc:
            sys.stderr.write("run-core-tasks: nothing was run: %s\n" % exc)
            return 3
    else:
        header["heron_commit"] = "unknown"  # a binary from elsewhere: only its hash says which one it is
    header["dirty"] = tree_is_dirty()
    header["binary_sha256"] = binary_sha256(binary)
    try:
        runs_by_task = load_existing(summary_path, header) if opts.resume else {}
    except UsageError as exc:
        sys.stderr.write("run-core-tasks: %s\n" % exc)
        return 2
    # A resumed summary keeps the tasks it already has, also when only some are asked for now.
    listed = [t for t in all_tasks if t in selected or t["id"] in runs_by_task]
    pending = [(t, n) for t in selected for n in range(1, opts.runs + 1)
               if n not in {r["run"] for r in runs_by_task.get(t["id"], [])}]

    failures = 0
    for task, number in pending:
        run = execute_run(task, number, opts, binary, fixtures_root)
        if run["error"] is not None:
            first = run["error"]
            sys.stderr.write("run-core-tasks: %s run %d was not measured (%s); retrying once\n" % (task["id"], number, first))
            run = execute_run(task, number, opts, binary, fixtures_root)
            run["attempts"], run["first_error"] = 2, first
        if run["error"] is not None:
            failures += 1
        runs_by_task.setdefault(task["id"], [])
        runs_by_task[task["id"]] = [r for r in runs_by_task[task["id"]] if r["run"] != number] + [run]
        write_atomically(summary_path, build_summary(header, listed, runs_by_task))
        print("%s run %d: %s" % (task["id"], number, "error" if run["error"] else ("pass" if run["pass"] else "fail")),
              flush=True)
    write_atomically(summary_path, build_summary(header, listed, runs_by_task))
    if failures:
        sys.stderr.write("run-core-tasks: %d run(s) could not be measured, even after one retry\n" % failures)
        return 1
    print("run-core-tasks: wrote %s" % summary_path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
