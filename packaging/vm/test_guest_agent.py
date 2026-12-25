"""python3 -m unittest discover -s packaging/vm"""

import importlib.util
import json
import pathlib
import socket
import time
import unittest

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
