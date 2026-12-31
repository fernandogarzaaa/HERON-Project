"""Tests for make_pairs.py.

    python3 -I -m unittest discover -s eval/spike -p 'test_*.py' -t eval/spike
"""

import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, EVAL)

import make_pairs  # noqa: E402
from check_gate import compute_totals  # noqa: E402

GATE = ["t%02d" % n for n in range(1, 11)]

def make_summary(topology, passes=40, tokens=1000, commit="abc"):
    tasks = []
    left = passes
    for task_id in GATE:
        runs = []
        for n in range(1, 6):
            ok = left > 0
            left -= 1 if ok else 0
            runs.append({"run": n, "pass": ok, "failed_rules": [], "reply": "%s %s run %d" % (topology, task_id, n),
                         "tokens": tokens, "ttft_ms": 100, "asks": 0, "error": None})
        tasks.append({"id": task_id, "counts_toward_gate": True, "runs": runs})
    return {"schema": 1, "heron_commit": commit, "provider": "claude-cli", "cli_version": "1.2.3",
            "topology": topology, "mode": "ask", "driver": "eve", "build": "debug", "runs_per_task": 5,
            "tasks": tasks, "totals": compute_totals(tasks)}


class PairsTests(unittest.TestCase):
    def setUp(self):
        self.env = make_summary("envelope")
        self.hyb = make_summary("hybrid")
        self.prompts = {t: "do %s" % t for t in GATE}

    def test_one_pair_per_gate_task_in_a_random_order(self):
        pairs, key = make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed")
        self.assertEqual(sorted(p["task"] for p in pairs), GATE)
        self.assertNotEqual([p["task"] for p in pairs], GATE)
        self.assertEqual([p["n"] for p in pairs], list(range(1, 11)))
        self.assertEqual([k["n"] for k in key], list(range(1, 11)))

    def test_key_matches_what_is_shown(self):
        pairs, key = make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed")
        for pair, entry in zip(pairs, key):
            self.assertEqual(pair["task"], entry["task"])
            self.assertEqual({entry["A"], entry["B"]}, {"envelope", "hybrid"})
            self.assertTrue(pair["A"].startswith(entry["A"] + " " + pair["task"]))
            self.assertTrue(pair["B"].startswith(entry["B"] + " " + pair["task"]))
            self.assertTrue(pair["A"].endswith("run %d" % entry[entry["A"] + "_run"]))

    def test_both_arms_appear_in_both_positions(self):
        _, key = make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed")
        self.assertEqual({k["A"] for k in key}, {"envelope", "hybrid"})

    def test_same_input_gives_same_sheet_and_other_seed_does_not(self):
        first = make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed")
        self.assertEqual(first, make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed"))
        self.assertNotEqual(first, make_pairs.build_pairs(self.env, self.hyb, self.prompts, "other"))

    def test_errored_runs_are_never_shown(self):
        for task in self.env["tasks"]:
            for run in task["runs"][1:]:
                run["error"] = "RunError: boom"
                run["reply"] = "BROKEN"
        pairs, key = make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed")
        self.assertFalse(any("BROKEN" in p["A"] + p["B"] for p in pairs))
        self.assertEqual({k["envelope_run"] for k in key}, {1})

    def test_an_arm_without_a_usable_run_is_marked(self):
        for run in self.hyb["tasks"][0]["runs"]:
            run["error"] = "x"
        pairs, key = make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed")
        bad = [k for k in key if k["task"] == "t01"][0]
        self.assertIsNone(bad["hybrid_run"])
        shown = [p for p in pairs if p["task"] == "t01"][0]
        self.assertIn(make_pairs.NO_REPLY, (shown["A"], shown["B"]))

    def test_the_sheet_names_no_topology(self):
        pairs, _ = make_pairs.build_pairs(self.env, self.hyb, self.prompts, "seed")
        text = make_pairs.render_pairs(pairs).replace("envelope vs hybrid", "")
        self.assertEqual(text.count("### Answer"), 20)
        for pair in pairs:  # the fake replies name their arm; the sheet must only show them verbatim
            self.assertIn(pair["A"], text)
        self.assertNotIn("Chosen default", text)
        self.assertIn("Better: ", text)

    def test_fences_in_a_reply_cannot_break_the_sheet(self):
        pairs = [{"n": 1, "task": "t01", "prompt": "p", "A": "a ```x``` b", "B": "b"}]
        self.assertEqual(make_pairs.render_pairs(pairs).count("```"), 4)


if __name__ == "__main__":
    unittest.main()
