#!/usr/bin/env python3
"""Uses a downloaded Heron on a clean Mac the way a new owner does, and says what goes wrong.

    python3 owner.py Heron-macos-universal.dmg OUT [--before OLDER.dmg] [--only STEP,STEP]

It takes over /Applications/Heron.app, ~/.heron, the login item and the address of api.openai.com, so it runs only on
a throwaway Mac (CI=true) that has never had Heron. It presses what is on the screen (ax.swift) and looks only at what
an owner can see; the stand-in AI's own record (ai.py) is used to tell who was asked what.

Each look ends as one of three: ok, FAULT, or "not tried" with the reason. OUT gets report.md, results.json, a picture
and the words of every screen. Exit code 0: no fault. 1: a fault. 2: the walk itself could not go on.
"""
import argparse
import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import time
import traceback

HERE = pathlib.Path(__file__).resolve().parent
HOME = pathlib.Path.home()
APP = pathlib.Path("/Applications/Heron.app")
DATA = HOME / ".heron"
AGENT = HOME / "Library/LaunchAgents/app.heron.desktop.agent.plist"
KEY = "sk-proj-standin-not-a-real-key"
PAGES = ["Today", "Chat", "Artifacts", "Inbox", "Memory", "Tasks", "Schedules", "Follow-ups", "Bills", "Activity", "Agents", "Office", "AI sessions",
         "Show Heron", "Jobs", "Runs", "Evolution", "Debugger", "Calls", "Practice", "Plugins", "Passwords"]
TABS = ["General", "Heron", "Appearance", "Model", "Permissions", "Connections", "Phone", "Usage", "Voice", "Agent Link", "Virtual Machine"]
# What macOS puts in front of an app: the download question, permissions, passwords.
ASKERS = ["CoreServicesUIAgent", "UserNotificationCenter", "universalAccessAuthWarn", "SecurityAgent", "NotificationCenter"]
IS_MANGO = "you are Mango"  # how the core tells the AI which agent it is
TROUBLE = re.compile(r"couldn.t|could not|can.t be|failed|went wrong|not available|isn.t set up", re.I)


def run(*command, wait=60, **more):
    return subprocess.run([str(c) for c in command], capture_output=True, text=True, timeout=wait, **more)


class Stuck(Exception):
    """The walk can't go on from here."""


class Owner:
    def __init__(self, out):
        self.out, self.results, self.count, self.step, self.seen_prompts, self.said = out, [], 0, "", [], set()
        self.older = False  # true while the version before an update is used: its faults are not the new one's
        (out / "pictures").mkdir(parents=True, exist_ok=True)
        (out / "words").mkdir(exist_ok=True)
        self.ax_tool = out / "ax"
        built = run("swiftc", "-O", HERE / "ax.swift", "-o", self.ax_tool, wait=300)
        if built.returncode:
            raise Stuck("ax.swift does not build:\n" + built.stderr[-3000:])

    # What was found

    def note(self, state, what, detail="", picture=None):
        if self.older and state == "FAULT":
            state, what = "older", f"{what} (in the version before the update)"
        self.results.append({"step": self.step, "state": state, "what": what, "detail": detail, "picture": picture})
        print(f"{state:>9}  {self.step}: {what}" + (f"\n           {detail}" if detail else ""), flush=True)

    def check(self, good, what, fault, detail="", picture=None):
        self.note("ok" if good else "FAULT", what if good else fault, detail, picture)
        return good

    # Eyes and hands

    def pid(self, name="Heron"):
        found = run("pgrep", "-x", name).stdout.split()
        return int(found[0]) if found else None

    def ax(self, *args, pid=None, wait=40):
        args = [args[0], pid or self.pid() or 0, *args[1:]] if args[0] not in ("type", "key") else args
        try:
            return run(self.ax_tool, *args, wait=wait)
        except subprocess.TimeoutExpired:
            return subprocess.CompletedProcess(args, 124, "", "no answer")

    def look(self, pid=None):
        answer = self.ax("dump", pid=pid)
        if answer.returncode == 3:
            raise Stuck("this Mac does not let the try-out read the screen (Accessibility)")
        return [json.loads(line) for line in answer.stdout.splitlines()]

    def words(self, window=None, pid=None):
        """All the text on the screen, as one string, but for the release notes of an update on offer: they name what the older release lacks."""
        lines = []
        for e in self.look(pid):
            if e["window"] == "Software Update" and e["role"] == "AXTextArea":
                continue
            if window is None or e["window"] == window:
                lines += [x for x in [*e["labels"], e["value"]] if x]
        return "\n".join(dict.fromkeys(lines))

    def picture(self, name):
        self.count += 1
        file = f"{self.count:02d}-{re.sub('[^a-z0-9]+', '-', name.lower()).strip('-')}"
        run("screencapture", "-x", "-t", "jpg", self.out / "pictures" / f"{file}.jpg")
        rows = [f"{'  ' * e['depth']}{e['role'][2:]} {' | '.join(e['labels'])}" + (f" = {e['value'][:200]}" if e["value"] and e["value"] not in e["labels"] else "") + ("" if e["enabled"] else " (off)")
                for e in self.look()]
        (self.out / "words" / f"{file}.txt").write_text("\n".join(rows) + "\n")
        return f"pictures/{file}.jpg"

    def has(self, *texts, window=None):
        shown = self.words(window)
        return next((t for t in texts if t in shown), None)

    def wait_for(self, *texts, seconds=20):
        end = time.time() + seconds
        while time.time() < end:
            if found := self.has(*texts):
                return found
            time.sleep(0.5)
        return None

    def press(self, label, role=None, seconds=8, needed=True, pid=None):
        end = time.time() + seconds
        while True:
            if self.ax("press", label, *([role] if role else []), pid=pid).returncode == 0:
                time.sleep(0.5)
                return True
            if time.time() > end:
                break
            time.sleep(0.5)
        if needed:
            raise Stuck(f"there is no “{label}” to press")
        return False

    def front(self):
        said = self.ax("front").stdout.strip()
        if said and said not in self.said:
            self.said.add(said)
            print(f"           Heron does not come to the front ({said})", flush=True)

    def fill(self, label, text, role=None):
        self.front()
        end = time.time() + 6
        while self.ax("write", label, text, *([role] if role else [])).returncode:
            if time.time() > end:
                print(f"           “{label}” does not take text directly, so it is typed", flush=True)
                if self.ax("focus", label, *([role] if role else [])).returncode:
                    raise Stuck(f"there is no “{label}” to write in")
                self.ax("key", "0", "cmd")
                self.ax("type", text)
                break
            time.sleep(0.5)
        time.sleep(0.3)

    def menu(self, *titles, needed=True):
        good = self.ax("menu", *titles).returncode == 0
        if needed and not good:
            raise Stuck("there is no menu " + " > ".join(titles))
        time.sleep(0.6)
        return good

    def prompts(self, answer=("Open", "Allow", "OK", "Continue")):
        """Answers what macOS asks, as an owner who says yes. Returns what was asked."""
        asked = []
        for name in ASKERS:
            pid = self.pid(name)
            said = self.words(pid=pid) if pid else ""
            if not said or "Heron" not in said:
                continue
            asked.append(f"{name}: {' / '.join(said.splitlines())[:300]}")
            self.picture(f"macos asks {name}")
            next((b for b in answer if self.press(b, "AXButton", seconds=0, needed=False, pid=pid)), None)
        self.seen_prompts += [a for a in asked if a not in self.seen_prompts]
        return asked

    # Everyday moves

    def open(self):
        # As from the Finder: launchd starts it, with launchd's short PATH and nothing from this shell.
        # It waits for the owner's answer when macOS asks about a download, so it runs beside.
        # “open” hands on what its own shell knows, so it gets only what the Finder would give.
        bare = {k: os.environ[k] for k in ("HOME", "USER", "LOGNAME", "TMPDIR") if k in os.environ} | {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
        subprocess.Popen(["/usr/bin/open", str(APP)], env=bare, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        end = time.time() + 60
        while time.time() < end:
            self.prompts()
            if self.pid() and self.look():
                self.front()
                return
            time.sleep(0.5)
        self.picture("did not open")
        raise Stuck("Heron did not open within a minute")

    def quit(self):
        self.menu("Heron", "Quit Heron", needed=False) or run("pkill", "-x", "Heron")
        end = time.time() + 20
        while self.pid() and time.time() < end:
            time.sleep(0.3)
        return not self.pid()

    def go(self, page):
        self.menu("Go", page)

    def asked(self):
        """What the stand-in AI was asked, oldest first."""
        file = self.out / "ai.log"
        return [json.loads(line) for line in file.read_text().splitlines()] if file.exists() else []

    def say(self, words, expect=None, seconds=30):
        """Writes in the chat and waits for the reply, or for a question. Returns "reply", "question" or None."""
        self.fill("Message", words)
        self.press("Send", "AXButton", seconds=2, needed=False) or self.ax("key", "36")
        end = time.time() + seconds
        while time.time() < end:
            shown = self.words()
            if "Don't allow" in shown:
                return "question"
            if (expect or "ECHO: " + words[:60]) in shown:
                return "reply"
            time.sleep(0.5)
        return None

    def settings(self, tab):
        if not any(e["role"] == "AXWindow" and e["window"] in TABS for e in self.look()):
            self.front()
            self.menu("Heron", "Settings…", needed=False) or self.ax("key", "43", "cmd")
            time.sleep(1.5)
        if not self.press(tab, "AXButton", seconds=3, needed=False):
            raise Stuck(f"Settings has no “{tab}” to press")
        time.sleep(1)

    def close_settings(self):
        if title := next((e["window"] for e in self.look() if e["role"] == "AXWindow" and e["window"] in TABS), None):
            self.ax("close", title)
            time.sleep(0.5)


# The walk. Each step is one thing an owner does.


def install(o, image):
    where = run("hdiutil", "attach", "-nobrowse", "-readonly", image, wait=120)
    volume = next((line.split("\t")[-1] for line in where.stdout.splitlines() if "/Volumes/" in line), None)
    if not volume:
        raise Stuck("the download does not open: " + where.stderr[-300:])
    inside = sorted(p.name for p in pathlib.Path(volume).iterdir() if not p.name.startswith("."))
    o.check("Applications" in inside, "The download opens and has the Applications folder to drag to", "The download has no Applications folder to drag Heron to", ", ".join(inside))
    shutil.rmtree(APP, ignore_errors=True)
    run("ditto", pathlib.Path(volume) / "Heron.app", APP, wait=180)
    run("hdiutil", "detach", volume)
    # A browser marks a download, and macOS then checks the app before its first start. The 1 stands for the drag to
    # Applications in the Finder: without it macOS runs the app from a hidden copy, where it can't update itself.
    run("xattr", "-r", "-w", "com.apple.quarantine", f"0183;{int(time.time()):x};Safari;", APP, wait=120)
    gate = run("spctl", "-a", "-vv", APP, wait=120)
    signed = "Notarized Developer ID" in gate.stderr
    if o.unsigned and not signed:
        o.note("not tried", "Whether macOS trusts the download", "this is an unsigned build for a check, not the file people get")
    else:
        o.check(signed, "macOS trusts the app (signed and checked by Apple)", "macOS would refuse to open this download", " ".join(gate.stderr.split())[:200])
    if not signed:
        # A build that was never meant for the public. The owner's first start is tried without the mark.
        run("xattr", "-r", "-d", "com.apple.quarantine", APP, wait=120)
    o.version = plistlib.loads((APP / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]


def first_open(o):
    began = time.time()
    o.open()
    shown = o.wait_for("Nice to meet you", "Before you start", "Heron couldn't start", seconds=40)
    shot = o.picture("first open")
    o.check(shown and shown != "Heron couldn't start", f"Heron opens and says hello ({time.time() - began:.0f} s)", "Heron does not get to its first page", shown or "", shot)


def first_run(o):
    o.fill("Your name", "Sam")
    o.picture("hello")
    o.press("Continue", "AXButton")
    if not o.wait_for("I've read these risks", seconds=20):
        raise Stuck("the risk notice does not come")
    o.press("I've read these risks")
    o.picture("risks")
    o.press("Accept and continue", "AXButton")
    if not o.wait_for("Use an API key instead", seconds=30):
        raise Stuck("the page for connecting an AI does not come")
    time.sleep(3)
    o.picture("which ai")
    o.press("Use an API key instead")
    o.wait_for("API key to connect", seconds=10)
    if o.ax("press", "API key)", "AXPopUpButton").returncode == 0:
        time.sleep(0.8)
        o.press("ChatGPT models (OpenAI API key)", "AXMenuItem", seconds=3, needed=False) or o.ax("key", "53")
    o.fill("API key to connect", KEY)
    o.picture("api key")
    o.press("Connect", "AXButton")
    end = time.time() + 30
    while time.time() < end and not any("Continue" in e["labels"] and e["enabled"] for e in o.look()):
        time.sleep(0.5)
    shot = o.picture("key connected")
    good = any("Continue" in e["labels"] and e["enabled"] for e in o.look())
    if not o.check(good, "An API key connects in the first-run guide", "The API key does not connect", "", shot):
        raise Stuck("no AI is connected")
    o.press("Continue", "AXButton")


def first_job(o):
    if not o.wait_for("Your first job", seconds=10):
        raise Stuck("the first job's page does not come")
    o.picture("first job")
    o.press("Plan my week", seconds=4, needed=False) or o.press("week")
    time.sleep(1)
    box = next((e for e in o.look() if e["role"] in ("AXTextField", "AXTextArea") and e["enabled"]), None)
    if not box:
        raise Stuck("the first job has no box to write in")
    o.fill(box["labels"][0] if box["labels"] else "", "Dentist on Monday, dinner with Ana on Friday", box["role"])
    o.press("Start", "AXButton")
    asks = o.wait_for("Don't allow", "first catch", seconds=40)
    if asks == "Don't allow":
        time.sleep(1.5)
        o.picture("first job asks")
        o.press("Allow", "AXButton", needed=False)
    done = o.wait_for("first catch", "That didn't work", "Here is what I found", seconds=40)
    shot = o.picture("first job done")
    saved = list(HOME.glob("Heron/my-week*.md")) + list(HOME.glob("Work/my-week*.md"))
    o.check(done == "first catch" and saved, "The first job asks, saves a file and shows it", "The first job does not end with a saved file", f"{done}; on the disk: {[str(s) for s in saved]}", shot)
    o.press("Continue", "AXButton", needed=False)
    o.wait_for("Go to Heron", seconds=10)
    o.picture("all set")
    o.press("Go to Heron", "AXButton")
    o.wait_for("Find your way around", seconds=8)
    o.picture("way around")
    o.press("Close", "AXButton", seconds=3, needed=False)
    time.sleep(1)
    o.check(bool(o.has("Conversations", "New conversation")), "After setup the owner lands in Heron", "After setup the main window does not show", "", o.picture("today"))


def pages(o):
    slow, trouble = [], []
    for page in PAGES:
        began = time.time()
        o.go(page)
        took = time.time() - began
        time.sleep(1.2)
        shown = o.words()
        shot = o.picture(f"page {page}")
        if took > 4:
            slow.append(f"{page} {took:.0f} s")
        trouble += [f"{page}: {line[:160]}" for line in shown.splitlines() if TROUBLE.search(line) and len(line) < 300]
        if not o.pid():
            o.note("FAULT", f"Heron closes when the owner opens {page}", "", shot)
            o.open()
    o.check(not slow, f"All {len(PAGES)} pages open", "Some pages keep the owner waiting", ", ".join(slow))
    if trouble:
        o.note("read", "Pages that speak of trouble on a fresh Mac (a person should read these)", "\n           ".join(dict.fromkeys(trouble)))


def settings_tabs(o):
    missing = []
    for tab in TABS:
        try:
            o.settings(tab)
            o.picture(f"settings {tab}")
        except Stuck:
            missing.append(tab)
    o.check(not missing, f"All {len(TABS)} Settings tabs open", "Some Settings tabs can't be reached", ", ".join(missing))


def updates(o):
    o.settings("General")
    shot = o.picture("settings updates")
    o.check(bool(o.has("Check for Updates")), "Settings has a button to check for updates", "Settings has no way to check for updates", "", shot)
    o.close_settings()
    if not o.check(o.menu("Heron", "Check for Updates…", needed=False), "The Heron menu has Check for Updates", "The Heron menu can't check for updates"):
        return
    said = o.wait_for("up to date", "newest version", "A new version", "An error", "Update Error", seconds=25)
    o.check(bool(said) and "rror" not in said, "Checking for updates gets an answer", "Checking for updates fails", said or "no answer in 25 s", o.picture("check for updates"))
    for button in ("OK", "Remind Me Later", "Cancel"):
        if o.press(button, "AXButton", seconds=0, needed=False):
            break


def chat(o):
    o.menu("File", "New Conversation")
    got = o.say("Hello there")
    o.check(got == "reply", "A message gets a reply", "A message gets no reply", "", o.picture("chat hello"))


def developer_tools(o):
    node = shutil.which("node") or next((p for p in ("/opt/homebrew/bin/node", "/usr/local/bin/node") if os.path.exists(p)), None)
    if not node or node.startswith("/usr/bin"):
        return o.note("not tried", "Whether agents find node and brew", "this Mac has no node outside /usr/bin")
    if o.say("run `node --version`", "RESULT:") == "question":
        time.sleep(1.2)
        o.press("Allow", "AXButton")
        o.wait_for("RESULT:", seconds=30)
    shot = o.picture("node version")
    result = next((r["results"][-1] for r in reversed(o.asked()) if r["results"]), "")
    o.check(bool(re.search(r"v\d+\.\d+", result)), "Agents can use developer tools the owner installed", "Agents can't find developer tools the owner installed", f"{node} is there; the agent got: {result[:200]!r}", shot)


def always_allow(o):
    o.menu("File", "New Conversation")
    first = o.say("run `touch plan.txt`", "RESULT:")
    if first != "question":
        return o.note("not tried", "What “Always allow” covers", "the first command was not asked about")
    time.sleep(1.2)
    shot = o.picture("always allow")
    if not o.press("Always allow", "AXButton", seconds=3, needed=False):
        return o.note("FAULT", "A question about an ordinary command has no “Always allow”", "", shot)
    time.sleep(1.5)  # the second question takes no answer in its first moment, so that a double press gives nothing away
    o.picture("always allow second question")
    o.press("Yes, always allow", "AXButton", seconds=2, needed=False)
    time.sleep(1)
    if o.has("Don't allow", "Yes, always allow"):
        return o.note("FAULT", "“Always allow” does not take the owner's yes", "", o.picture("always allow stays"))
    o.wait_for("RESULT:", seconds=20)
    o.menu("File", "New Conversation")
    again = []
    for command in ("touch notes.txt", "mkdir drafts", "cp plan.txt drafts/plan.txt"):
        if o.say(f"run `{command}`", "RESULT:") == "question":
            again.append(command)
            time.sleep(1.2)
            o.picture("asks again")
            o.press("Allow", "AXButton")
            o.wait_for("RESULT:", seconds=20)
        o.menu("File", "New Conversation")
    o.check(not again, "After “Always allow”, ordinary commands in the same folder go on without asking", "After “Always allow”, Heron still asks about ordinary commands in the same folder", "asked again about: " + ", ".join(again) if again else "", shot)


def agents(o):
    o.go("Agents")
    # Since 0.4.4 a window opens for it, and its button names the agent.
    if o.press("Add an agent", "AXButton", seconds=2, needed=False):
        o.press("Start empty", "AXButton")
        o.picture("new agent")
    o.fill("New agent name", "Mango")
    o.press("Add Mango", "AXButton", seconds=2, needed=False) or o.press("Add agent", "AXButton")
    time.sleep(2)
    made = o.has("Mango")
    o.check(bool(made), "An agent can be made", "No agent is made", "", o.picture("agent made"))
    if not made:
        return
    o.go("Chat")
    o.menu("File", "New Conversation")
    chosen = lambda: next((e["value"] for e in o.look() if "Agent" in e["labels"] and e["value"]), "")
    o.press("Agent", "AXMenuButton", seconds=2, needed=False) or o.press("Agent", "AXPopUpButton", seconds=2, needed=False) or o.ax("click", "Agent")
    time.sleep(0.6)
    o.press("Mango", "AXMenuItem", seconds=3, needed=False)
    time.sleep(0.5)
    o.picture("mango chosen")
    o.say("Pineapple question")
    asked = [r for r in o.asked() if r["words"].startswith("Pineapple question")]
    if not asked or IS_MANGO not in asked[-1]["system"]:
        return o.note("not tried", "Whether an agent keeps its own chat", f"Mango could not be chosen in the chat (chip says {chosen()!r})")
    # Back to Heron in another chat, then into Mango's chat again, and a reply there.
    o.menu("File", "New Conversation")
    o.press("Agent", "AXMenuButton", seconds=1, needed=False) or o.press("Agent", "AXPopUpButton", seconds=1, needed=False) or o.ax("click", "Agent")
    time.sleep(0.6)
    o.press("Heron", "AXMenuItem", seconds=3, needed=False)
    o.say("Something else")
    hit = o.ax("hit", "Pineapple question", "AXButton").stdout.strip()
    if not o.wait_for("ECHO: Pineapple", seconds=5):
        print(f"           the older chat does not open: {hit or 'not found'}", flush=True)
    shot = o.picture("mango chat again")
    if not o.has("ECHO: Pineapple"):
        return o.note("not tried", "Whether a reply in an agent's chat goes to that agent", "the try-out could not open the older chat", shot)
    o.say("And the second part")
    answered = [r for r in o.asked() if r["words"].startswith("And the second part")]
    good = bool(answered) and IS_MANGO in answered[-1]["system"]
    o.check(good, "A reply in an agent's chat goes to that agent", "A reply in an agent's chat goes to Heron instead", "", o.picture("reply in mango chat"))


def old_chats(o):
    first = "Chat number 1"
    for n in range(1, 11):
        o.menu("File", "New Conversation")
        o.say(f"Chat number {n} begins", seconds=12)
    time.sleep(1)
    shot = o.picture("ten chats")
    shown = o.words()
    o.check("Chat number 1 begins" in shown or re.search(r"Show all|Show more|All conversations", shown), "Older conversations can be reached", "Conversations older than the newest eight can't be opened", "", shot)


def connections(o):
    o.settings("Connections")
    time.sleep(2)
    shot = o.picture("connections")
    rows = o.look()
    for company in ("Google", "Microsoft"):
        ready = any(f"Sign in with {company}" in e["labels"] and e["enabled"] for e in rows)
        own = any(re.search(f"Set up {company} sign-in", " ".join(e["labels"])) and e["enabled"] for e in rows)
        o.check(ready or own, f"{company} sign-in can be started", f"{company} sign-in is a dead end: the button is off and nothing says how to set it up", "", shot)
        if ready:
            o.note("not tried", f"Whether signing in with {company} works", "it needs a real account")
    o.press("Browse and manage connected apps", seconds=4)
    time.sleep(1.5)
    o.picture("apps")
    if o.press("Connect Gmail", "AXButton", seconds=3, needed=False):
        time.sleep(1)
        o.press("Connect", "AXButton", seconds=3, needed=False)
        said = o.wait_for("is connected", "Disconnect", "Finish in your browser", "can't be connected here", "That didn't work", seconds=25)
        o.check(said not in ("is connected", "Disconnect"), "Gmail does not claim to be connected without a sign-in", "Gmail says it is connected although nobody signed in", said or "no answer in 25 s", o.picture("gmail app"))
        o.press("Close", "AXButton", seconds=2, needed=False)
    o.press("Done", "AXButton", seconds=2, needed=False)
    o.close_settings()


def talk(o):
    """Talk with a made-up microphone that carries a computer voice. See voice.sh for how it gets there."""
    wav = os.environ.get("TRYOUT_SPEECH")
    o.go("Chat")
    o.menu("File", "New Conversation")
    before = len(o.asked())
    o.press("Talk", "AXButton")
    asked, end = [], time.time() + 15
    while time.time() < end:
        asked += o.prompts()
        time.sleep(1)
    shot = o.picture("talk")
    listening = o.has("Microphone on", "End Talk")
    if not listening:
        line = next((x for x in o.words().splitlines() if re.search("microphone|speech", x, re.I)), "")
        o.note("not tried", "Talk", f"it did not start on this Mac: {line[:200]}", shot)
        return
    if not wav:
        o.note("not tried", "Whether Talk hears words", "this Mac has no microphone")
    else:
        run("afplay", wav)
        time.sleep(8)
        heard = [r["words"] for r in o.asked()[before:]]
        o.check(any(re.search("weather|tomorrow", h, re.I) for h in heard), "Talk hears what is said", "Talk is on but hears no words, although this Mac's own recognition does", f"heard: {heard}", o.picture("talk heard"))
    o.press("End Talk", "AXButton", seconds=2, needed=False)


def login_item(o):
    o.settings("General")
    # Its name since 0.4.4 comes second.
    if not any(o.press(name, seconds=3, needed=False) for name in ("Launch Heron at login", "Keep schedules running after I quit")):
        raise Stuck("there is no “Launch Heron at login”")
    time.sleep(3)
    o.picture("login item on")
    o.close_settings()
    o.check(AGENT.exists(), "“Launch Heron at login” can be turned on", "“Launch Heron at login” does nothing", o.has("Another Heron") or "")
    reopen(o, "with “Launch Heron at login” on")


def reopen(o, when):
    if not o.check(o.quit(), "Heron quits", "Heron does not quit"):
        run("pkill", "-9", "-x", "Heron")
    time.sleep(12)  # launchd needs up to ten seconds to start the helper
    o.open()
    o.wait_for("Conversations", "core stopped", seconds=40)
    time.sleep(6)
    shot = o.picture(f"opened again {when}")
    o.check(not o.has("Another Heron"), f"Heron opens again as usual {when}", f"Heron speaks of “Another Heron” when it is opened again {when}", "", shot)
    o.check(not o.has("core stopped", "couldn't start"), f"Heron's core runs {when}", f"Heron's core does not start {when}", "", shot)
    o.check(bool(o.has("Chat number", "Hello there", "Plan my week", "Pineapple")), f"The conversations are still there {when}", f"The conversations are gone {when}", "", shot)


def press_update(o):
    """Heron's own way: Check for Updates, install, and it opens again by itself. The new release must be public."""
    was, pid = o.version, o.pid()
    o.menu("Heron", "Check for Updates…")
    said = o.wait_for("is now available", "A new version", "up to date", "Update Error", "can’t be updated", seconds=40)
    shot = o.picture("update offered")
    if not o.check(said in ("is now available", "A new version"), "Heron offers the new version", "Heron does not offer the new version", said or "no answer in 40 s", shot):
        raise Stuck("there is no update to install")
    o.press("Install Update", "AXButton")
    end = time.time() + 300
    while time.time() < end and o.pid() in (pid, None):
        for button in ("Install and Relaunch", "Install & Relaunch"):
            o.pid() and o.press(button, "AXButton", seconds=0, needed=False)
        o.prompts()
        time.sleep(1)
    time.sleep(8)
    o.version = plistlib.loads((APP / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    shot = o.picture("after the update")
    o.older = False
    o.check(o.version != was and o.pid() not in (pid, None), f"The update button brings {was} to {o.version} and opens Heron again", "The update button does not bring the new version", f"installed: {o.version}, running: {bool(o.pid())}", shot)


def crashes(o):
    found = [p for folder in (HOME / "Library/Logs/DiagnosticReports", pathlib.Path("/Library/Logs/DiagnosticReports")) if folder.exists() for p in folder.glob("[Hh]eron*")]
    for p in found:
        shutil.copy2(p, o.out)
    o.check(not found, "Nothing crashed", "Heron crashed along the way", ", ".join(p.name for p in found))


WALK = [first_open, first_run, first_job, chat, developer_tools, always_allow, agents, old_chats, pages, settings_tabs, updates, connections, talk, login_item, crashes]


def report(o, image):
    faults = [r for r in o.results if r["state"] == "FAULT"]
    lines = [f"# Heron {getattr(o, 'version', '?')} as a new owner", "", f"File: {pathlib.Path(image).name}. Mac: macOS {run('sw_vers', '-productVersion').stdout.strip()}, never had Heron. The AI was a stand-in.", "",
             f"**{len(faults)} faults**, {sum(r['state'] == 'ok' for r in o.results)} things fine, {sum(r['state'] == 'not tried' for r in o.results)} not tried.", ""]
    for state, title in (("FAULT", "Faults"), ("not tried", "Not tried"), ("older", "In the version before the update"), ("read", "For a person to read"), ("ok", "Fine")):
        rows = [r for r in o.results if r["state"] == state]
        if rows:
            lines += [f"## {title}", ""] + [f"- {r['what']}." + (f" ({r['detail']})" if r["detail"] else "") + (f" [picture]({r['picture']})" if r["picture"] else "") for r in rows] + [""]
    if o.seen_prompts:
        lines += ["## What macOS asked", ""] + [f"- {p}" for p in o.seen_prompts] + [""]
    (o.out / "report.md").write_text("\n".join(lines))
    (o.out / "results.json").write_text(json.dumps(o.results, indent=1))
    return faults


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("image")
    parser.add_argument("out", type=pathlib.Path)
    parser.add_argument("--before", help="an older Heron to install and use first, then replace")
    parser.add_argument("--button", action="store_true", help="with --before: update with Heron's own button, which needs a public release")
    parser.add_argument("--unsigned", action="store_true", help="the file is an unsigned build, which macOS can't trust")
    parser.add_argument("--only", default="", help="steps to walk, with commas between; setup always runs")
    parser.add_argument("--known", type=pathlib.Path, help="faults this version is known to have, one a line: finding them all is the good end")
    args = parser.parse_args()
    if args.before and args.unsigned:
        parser.error("an update needs the signed file. macOS keeps what a signed Heron stored in the Keychain from an unsigned one, so Heron waits for a password no owner would be asked for. Try the signed draft release.")
    if os.environ.get("CI") != "true" or sys.platform != "darwin" or DATA.exists() or APP.exists():
        sys.exit("This takes over Heron's place on the Mac. It runs only on a throwaway Mac (CI=true) without Heron.")
    args.out.mkdir(parents=True, exist_ok=True)
    o = Owner(args.out.resolve())
    o.unsigned = args.unsigned
    only = set(args.only.split(",")) - {""}
    walk, broken, stuck = [s for s in WALK if not only or s.__name__ in only or s in (first_open, first_run, first_job, crashes)], False, []

    def take(step, *more):
        nonlocal broken
        o.step = step.__name__.replace("_", " ")
        try:
            step(o, *more)
        except Exception as problem:
            shot = None
            try:
                shot = o.picture(f"stuck {o.step}")
            except Exception:
                pass
            if not isinstance(problem, Stuck):
                traceback.print_exc()
            stuck.append(o.step)
            o.note("not tried", f"The rest of “{o.step}”", str(problem)[:300], shot)
            if step in (install, first_open, first_run):
                broken = True
            o.ax("key", "53")

    take(install, args.before or args.image)
    if args.before:
        o.older = True
        for step in (first_open, first_run, first_job, chat, login_item):
            broken or take(step)

        def update(o):
            if args.button:
                press_update(o)
            else:
                o.quit()
                time.sleep(12)
                o.older = False
                install(o, args.image)
            reopen(o, "after the update")
        broken or take(update)
        for step in (chat, pages, settings_tabs, updates, crashes):
            broken or take(step)
    else:
        for step in walk:
            broken or take(step)
    faults = report(o, args.image)
    o.quit()
    print((o.out / "report.md").read_text())
    if args.known and not broken:
        known, found = set(args.known.read_text().splitlines()) - {""}, {r["what"] for r in faults}
        print("\n".join([f"MISSED: {k}" for k in sorted(known - found)] + [f"NEW: {n}" for n in sorted(found - known)]) or f"All {len(known)} known faults were found again, and no other.")
        sys.exit(2 if stuck else 1 if known != found else 0)
    if stuck:
        print(f"Not finished: {', '.join(stuck)}. A screen may have changed: the try-out must follow it before this counts as tried.")
    sys.exit(2 if broken or stuck else 1 if faults else 0)


if __name__ == "__main__":
    main()
