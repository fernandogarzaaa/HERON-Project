"""python3 -m unittest discover -s packaging/vm"""

import base64
import importlib.util
import json
import os
import pathlib
import socket
import tempfile
import time
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location("guest_agent", pathlib.Path(__file__).with_name("guest-agent.py"))
agent = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agent)


class Lines:
    """Stands in for the socket."""

    def __init__(self):
        self.data = b""

    def sendall(self, data):
        self.data += data


def run(command, timeout=10):
    lines = Lines()
    started = time.monotonic()
    agent.run_exec(lines, {"id": "a", "command": command, "timeout_secs": timeout})
    took = time.monotonic() - started
    frames = [json.loads(line) for line in lines.data.splitlines()]
    out = "".join(f["data"] for f in frames if f["stream"] == "stdout")
    err = "".join(f["data"] for f in frames if f["stream"] == "stderr")
    return out, err, frames[-1]["code"], took, len(lines.data)


class Exec(unittest.TestCase):
    def test_output_and_exit_code(self):
        out, err, code, _, _ = run("echo one; echo two >&2; exit 3")
        self.assertEqual((out, err, code), ("one\n", "two\n", 3))

    def test_a_background_program_does_not_hold_the_reply(self):
        out, _, code, took, _ = run("sleep 5 & echo started")
        self.assertEqual((out, code), ("started\n", 0))
        self.assertLess(took, 3)

    def test_a_timeout_ends_everything_the_command_started(self):
        out, err, code, took, _ = run("sleep 87654; echo late", timeout=1)
        self.assertEqual((out, code), ("", -1))
        self.assertIn("[timed out]", err)
        self.assertLess(took, 3)
        self.assertEqual(run("pgrep -fx 'sleep 87654'")[0], "")

    def test_long_output_keeps_both_ends_and_fits_in_a_reply(self):
        out, _, _, _, size = run("echo first; head -c 3000000 /dev/zero; echo last")
        self.assertTrue(out.startswith("first\n") and out.endswith("last\n"))
        self.assertIn("bytes left out", out)
        self.assertLess(size, agent.MAX_FRAME)


class Gui(unittest.TestCase):
    """With stand-ins for the guest's screenshot and pointer tools."""

    def setUp(self):
        self.tools = tempfile.TemporaryDirectory()
        self.addCleanup(self.tools.cleanup)
        patch = mock.patch.dict(os.environ, {"PATH": f"{self.tools.name}:/usr/bin:/bin", "DISPLAY": ":0"})
        patch.start()
        self.addCleanup(patch.stop)

    def tool(self, name, script):
        path = pathlib.Path(self.tools.name, name)
        path.write_text("#!/bin/sh\n" + script)
        path.chmod(0o755)

    def act(self, action, **more):
        lines = Lines()
        agent.run_gui(lines, {"id": "a", "action": action, **more})
        gui, last = [json.loads(line) for line in lines.data.splitlines()]
        self.assertEqual((gui["stream"], last["stream"]), ("gui", "exit"))
        self.assertEqual(gui["ok"], last["code"] == 0)
        self.assertLess(len(lines.data), agent.MAX_FRAME)
        return gui

    def test_a_failed_screenshot_is_not_answered_with_the_last_one(self):
        self.tool("scrot", 'printf first > "$2"\n')
        self.assertEqual(base64.b64decode(self.act("screenshot")["png_base64"]), b"first")
        self.tool("scrot", "exit 2\n")
        failed = self.act("screenshot")
        self.assertFalse(failed["ok"])
        self.assertNotIn("png_base64", failed)
        self.tool("scrot", "exit 0\n")
        self.assertFalse(self.act("screenshot")["ok"], "it says it worked and leaves no picture")

    def test_a_screenshot_is_whole_or_refused(self):
        self.tool("scrot", 'head -c 2000000 /dev/zero > "$2"\n')
        self.assertEqual(len(base64.b64decode(self.act("screenshot")["png_base64"])), 2_000_000)
        self.tool("scrot", 'head -c 7000000 /dev/zero > "$2"\n')
        self.assertIn("too large", self.act("screenshot")["error"])

    def test_an_action_that_failed_says_so(self):
        actions = [("click", {"x": 1, "y": 2}), ("double_click", {"x": 1, "y": 2}), ("type_text", {"text": "a"}),
                   ("key_press", {"key": "Return"}), ("scroll", {"dy": 3})]
        self.tool("xdotool", "exit 0\n")
        for action, more in actions:
            self.assertTrue(self.act(action, **more)["ok"], action)
        self.tool("xdotool", "echo no such window >&2\nexit 1\n")
        for action, more in actions:
            self.assertIn("no such window", self.act(action, **more).get("error", ""), action)


class Reconnect(unittest.TestCase):
    def test_a_host_that_hangs_up_is_an_os_error(self):
        # main() connects again on OSError, so a closed connection must be one.
        ours, theirs = socket.socketpair()
        theirs.close()
        with self.assertRaises(OSError):
            agent.run_exec(ours, {"id": "a", "command": "echo hi"})
        ours.close()


if __name__ == "__main__":
    unittest.main()
