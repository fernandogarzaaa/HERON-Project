#!/usr/bin/env python3
"""The update from a released Heron whose login item is at work, with the real launchd.

    python3 packaging/macos/login-item-test.py <folder with the released Heron.app> <the new heron>

It uses the real ~/.heron and the real login item, so it runs only on a throwaway Mac (CI=true) that has
neither. It checks: the old login item is not ended in the middle of a job, the job runs once, the new
Heron then does the background work, and its own login item waits until Heron is closed.
"""
import fcntl, http.server, json, os, pathlib, shutil, sqlite3, subprocess, sys, threading, time, urllib.request

LABEL = "app.heron.desktop.agent"
HOME = pathlib.Path.home()
DATA = HOME / ".heron"
PLIST = HOME / "Library/LaunchAgents" / f"{LABEL}.plist"
JOB_SECONDS = 15
asked = []


class Model(http.server.BaseHTTPRequestHandler):
    """A model that takes its time."""

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        asked.append(time.time())
        time.sleep(JOB_SECONDS)
        usage = {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
        if body.get("stream"):
            part = {"id": "x", "model": "slow", "choices": [{"index": 0, "delta": {"role": "assistant", "content": "Done."}, "finish_reason": "stop"}], "usage": usage}
            data, kind = f"data: {json.dumps(part)}\n\ndata: [DONE]\n\n".encode(), "text/event-stream"
        else:
            whole = {"id": "x", "model": "slow", "choices": [{"index": 0, "message": {"role": "assistant", "content": "Done."}, "finish_reason": "stop"}], "usage": usage}
            data, kind = json.dumps(whole).encode(), "application/json"
        self.send_response(200)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


def check(ok, what):
    print(("ok: " if ok else "FAILED: ") + what, flush=True)
    if not ok:
        log = DATA / "daemon.log"
        print(log.read_text()[-3000:] if log.exists() else "no daemon.log", file=sys.stderr)
        sys.exit(1)


def until(what, test, seconds):
    end = time.time() + seconds
    while not test():
        if time.time() > end:
            check(False, f"{what} (waited {seconds} s)")
        time.sleep(0.2)
    print("ok: " + what, flush=True)


def helper_pid():
    out = subprocess.run(["launchctl", "print", f"gui/{os.getuid()}/{LABEL}"], capture_output=True, text=True).stdout
    return next((int(line.split("=")[1]) for line in out.splitlines() if line.strip().startswith("pid = ")), None)


def taken():
    with open(DATA / "background.lock", "a") as f:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return False
        except BlockingIOError:
            return True


def runs():
    with sqlite3.connect(DATA / "heron.db", timeout=10) as db:
        return [row[0] for row in db.execute("SELECT status FROM job_runs ORDER BY id")]


class Core:
    def __init__(self, cli):
        self.process = subprocess.Popen([cli, "serve", "--no-open", "--port", "0", "--print-endpoint"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.line = json.loads(self.process.stdout.readline())

    def call(self, path, body=None):
        request = urllib.request.Request(f"http://127.0.0.1:{self.line['port']}/api{path}", data=None if body is None else json.dumps(body).encode(), headers={"x-heron-token": self.line["token"], "content-type": "application/json"})
        with urllib.request.urlopen(request, timeout=30) as answer:
            text = answer.read()
        return json.loads(text) if text else None

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=20)


def main():
    folder, new = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]).resolve()
    cli = folder / "Heron.app/Contents/MacOS/heron-cli"
    if os.environ.get("CI") != "true" or DATA.exists() or PLIST.exists():
        sys.exit("This test takes over ~/.heron and Heron's login item. It runs only on a throwaway Mac without them.")
    model = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Model)
    threading.Thread(target=model.serve_forever, daemon=True).start()
    DATA.mkdir(mode=0o700)
    (DATA / "config.toml").write_text(f'[llm]\nbase_url = "http://127.0.0.1:{model.server_port}/v1"\nmodel = "slow"\n\n[agent]\nauto_memory = false\n')

    try:
        # The released Heron: the switch is turned on, and a job is due soon.
        core = Core(cli)
        core.call("/risk-notice", {"version": core.call("/risk-notice")["version"]})
        check(core.call("/service", {"on": True})["installed"], "the released Heron installed its login item")
        core.call("/schedules", {"name": "report", "prompt": "Write the report.", "when": "in 1 minutes"})
        core.close()
        until("its login item does the background work", taken, 30)
        old = helper_pid()
        until("its login item began the job", lambda: bool(asked), 120)

        # The update puts a new program in the place of the old one, as Sparkle does, and opens it.
        shutil.move(folder / "Heron.app", folder / "before.app")
        cli.parent.mkdir(parents=True)
        shutil.copy2(new, cli)
        core = Core(cli)
        check(core.line["background_owner"], "the new Heron does not speak of another one")
        check(helper_pid() == old and runs() == ["running"], "the old login item is still in its job")
        until("the job finished", lambda: runs() != ["running"], 60)
        check(runs() == ["ok"], f"it finished well: {runs()}")
        until("the old login item was replaced", lambda: helper_pid() not in (None, old), 60)
        until("the new Heron does the background work", lambda: core.call("/usage")["background_owner"], 30)
        time.sleep(15)
        check(len(asked) == 1 and runs() == ["ok"], "the job ran once")

        waiting = helper_pid()
        core.close()
        until("the new login item takes over when Heron closes", taken, 30)
        check(helper_pid() == waiting, "and it is the one that waited")

        began = time.time()
        core = Core(cli)
        check(core.line["background_owner"] and time.time() - began < 15, "opening Heron again makes it step back")
        until("launchd started it again, and it waits", lambda: helper_pid() not in (None, waiting), 40)
        check(core.call("/usage")["background_owner"], "Heron keeps the background work")
        core.close()
    finally:
        subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{LABEL}"], capture_output=True)
        PLIST.unlink(missing_ok=True)
    print("login-item-test: all passed")


if __name__ == "__main__":
    main()
