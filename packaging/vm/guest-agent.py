#!/usr/bin/env python3
"""Heron Linux guest agent.

Speaks newline-delimited JSON over virtio-vsock to the host (CID 2, port 5022).
Commands and GUI actions run in the guest. Nothing here starts a host process.
"""

from __future__ import annotations

import base64
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import tempfile
import time

PORT = 5022
HOST_CID = 2
ID_RE = re.compile(r"[A-Za-z0-9_-]{1,64}")
MAX_FRAME = 8_000_000
# Kept of each of stdout and stderr. The host refuses a reply over 8 MB, and JSON can make a byte six.
MAX_OUTPUT = 500_000
# A screenshot, before base64 adds a third.
MAX_PICTURE = 5_900_000


def send(sock: socket.socket, payload: dict) -> None:
    line = json.dumps(payload, separators=(",", ":")) + "\n"
    sock.sendall(line.encode("utf-8"))


def mount_shares() -> None:
    for index in range(8):
        tag = f"heron-share-{index}"
        dest = f"/mnt/heron/{index}"
        os.makedirs(dest, exist_ok=True)
        subprocess.run(
            ["mount", "-t", "virtiofs", tag, dest],
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )


def ensure_display() -> str:
    current = os.environ.get("DISPLAY", "")
    if current:
        return current
    if os.path.exists("/tmp/.X11-unix/X0"):
        os.environ["DISPLAY"] = ":0"
        return ":0"
    if shutil.which("Xvfb"):
        subprocess.Popen(
            ["Xvfb", ":99", "-screen", "0", "1280x800x24"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        time.sleep(0.3)
        os.environ["DISPLAY"] = ":99"
        return ":99"
    return ""


def browser_bin() -> str | None:
    for name in ("chromium", "chromium-browser", "google-chrome"):
        found = shutil.which(name)
        if found:
            return found
    return None


def chunk_text(text: str, size: int = 4096) -> list[str]:
    if text == "":
        return []
    return [text[i : i + size] for i in range(0, len(text), size)]


def read_output(handle) -> bytes:
    """The output in a file, or its two ends when it is long."""
    size = handle.seek(0, os.SEEK_END)
    handle.seek(0)
    if size <= MAX_OUTPUT:
        return handle.read(size)
    half = MAX_OUTPUT // 2
    head = handle.read(half)
    handle.seek(size - half)
    return head + f"\n[{size - 2 * half} bytes left out]\n".encode() + handle.read(half)


def run_exec(sock: socket.socket, req: dict) -> None:
    ident = str(req.get("id") or "")
    command = str(req.get("command") or "")
    timeout = int(req.get("timeout_secs") or 30)
    timeout = max(1, min(timeout, 1800))
    cwd = "/mnt/heron/0" if os.path.isdir("/mnt/heron/0") else "/"
    try:
        # Files, not pipes: a pipe stays open as long as anything the command left in the background.
        with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
            proc = subprocess.Popen(
                ["/bin/bash", "-lc", command],
                cwd=cwd,
                stdout=stdout,
                stderr=stderr,
                stdin=subprocess.DEVNULL,
                start_new_session=True,
            )
            try:
                code = proc.wait(timeout=timeout)
                note = b""
            except subprocess.TimeoutExpired:
                # The whole session: killing bash alone leaves what it started running.
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()
                code = -1
                note = b"\n[timed out]"
            out, err = read_output(stdout), read_output(stderr) + note
    except OSError as exc:
        out, err, code = b"", str(exc).encode(), -1
    for piece in chunk_text(out.decode("utf-8", "replace")):
        send(sock, {"v": 1, "id": ident, "stream": "stdout", "data": piece})
    for piece in chunk_text(err.decode("utf-8", "replace")):
        send(sock, {"v": 1, "id": ident, "stream": "stderr", "data": piece})
    send(sock, {"v": 1, "id": ident, "stream": "exit", "code": code})


def gui_error(sock: socket.socket, ident: str, message: str) -> None:
    send(sock, {"v": 1, "id": ident, "stream": "gui", "ok": False, "error": message})
    send(sock, {"v": 1, "id": ident, "stream": "exit", "code": 1})


def run_tool(command: list[str]) -> str:
    """Run a screenshot or pointer tool. Returns why it failed, or nothing."""
    try:
        done = subprocess.run(command, check=False, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    except OSError as exc:
        return str(exc)
    if done.returncode == 0:
        return ""
    said = done.stderr.decode("utf-8", "replace").strip()[:500]
    return said or f"{os.path.basename(command[0])} failed with code {done.returncode}"


def run_gui(sock: socket.socket, req: dict) -> None:
    ident = str(req.get("id") or "")
    action = str(req.get("action") or "")
    display = ensure_display()
    if action not in ("screenshot", "launch_browser") and not display:
        gui_error(sock, ident, "no display in the guest")
        return
    if action == "screenshot":
        tool = shutil.which("scrot") or shutil.which("import")
        if not tool:
            gui_error(sock, ident, "screenshot tool is not installed")
            return
        options = ["-o"] if os.path.basename(tool) == "scrot" else ["-window", "root"]
        # A new folder each time, so an earlier picture is never sent as this one.
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "shot.png")
            problem = run_tool([tool, *options, path])
            raw = b""
            if not problem and os.path.exists(path):
                with open(path, "rb") as handle:
                    raw = handle.read(MAX_PICTURE + 1)
        if problem or not raw:
            gui_error(sock, ident, f"screenshot failed: {problem or 'no picture was made'}")
            return
        if len(raw) > MAX_PICTURE:
            gui_error(sock, ident, "the screenshot is too large to send")
            return
        encoded = base64.b64encode(raw).decode("ascii")
        send(sock, {"v": 1, "id": ident, "stream": "gui", "ok": True, "png_base64": encoded, "width": 1280, "height": 800})
        send(sock, {"v": 1, "id": ident, "stream": "exit", "code": 0})
        return
    if action != "launch_browser" and not shutil.which("xdotool"):
        gui_error(sock, ident, "xdotool is not installed")
        return
    problem = ""
    if action == "click":
        problem = run_tool(["xdotool", "mousemove", str(int(req.get("x") or 0)), str(int(req.get("y") or 0)), "click", "1"])
    elif action == "double_click":
        problem = run_tool(["xdotool", "mousemove", str(int(req.get("x") or 0)), str(int(req.get("y") or 0)), "click", "--repeat", "2", "1"])
    elif action == "type_text":
        problem = run_tool(["xdotool", "type", "--delay", "12", "--", str(req.get("text") or "")])
    elif action == "key_press":
        problem = run_tool(["xdotool", "key", "--", str(req.get("key") or "")])
    elif action == "scroll":
        dy = int(req.get("dy") or 0)
        dx = int(req.get("dx") or 0)
        button = "5" if dy > 0 else "4"
        if dx and not dy:
            button = "7" if dx > 0 else "6"
        times = min(20, abs(dy) or abs(dx) or 1)
        for _ in range(times):
            problem = run_tool(["xdotool", "click", button])
            if problem:
                break
    elif action == "launch_browser":
        url = str(req.get("url") or "")
        if not (url.startswith("https://") or url.startswith("http://")):
            gui_error(sock, ident, "only http and https urls are opened")
            return
        browser_id = str(req.get("browser_id") or "default")
        if not ID_RE.fullmatch(browser_id):
            gui_error(sock, ident, "browser id is not allowed")
            return
        binary = browser_bin()
        if not binary:
            gui_error(sock, ident, "browser is not installed")
            return
        profile = f"/tmp/heron-browsers/{browser_id}"
        os.makedirs(profile, exist_ok=True)
        env = os.environ.copy()
        if display:
            env["DISPLAY"] = display
        subprocess.Popen(
            [binary, f"--user-data-dir={profile}", "--no-first-run", "--new-window", url],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    else:
        gui_error(sock, ident, "unknown gui action")
        return
    if problem:
        gui_error(sock, ident, f"{action} failed: {problem}")
        return
    send(sock, {"v": 1, "id": ident, "stream": "gui", "ok": True})
    send(sock, {"v": 1, "id": ident, "stream": "exit", "code": 0})


def handle(sock: socket.socket, req: dict) -> None:
    op = req.get("op")
    if op == "exec":
        run_exec(sock, req)
    elif op == "gui":
        run_gui(sock, req)
    else:
        ident = str(req.get("id") or "")
        send(sock, {"v": 1, "id": ident, "stream": "stderr", "data": "unknown op"})
        send(sock, {"v": 1, "id": ident, "stream": "exit", "code": 1})


def serve(sock: socket.socket) -> None:
    buf = b""
    while True:
        chunk = sock.recv(65536)
        if not chunk:
            return
        buf += chunk
        if len(buf) > MAX_FRAME:
            return
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            if not line.strip():
                continue
            try:
                req = json.loads(line.decode("utf-8"))
            except json.JSONDecodeError:
                continue
            if isinstance(req, dict):
                handle(sock, req)


def connect() -> socket.socket:
    while True:
        try:
            sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
            sock.connect((HOST_CID, PORT))
            return sock
        except OSError:
            time.sleep(0.5)


def main() -> None:
    mount_shares()
    while True:
        sock = connect()
        try:
            serve(sock)
        except OSError:
            pass  # The host hung up. Connect again.
        finally:
            sock.close()
            mount_shares()


if __name__ == "__main__":
    main()
