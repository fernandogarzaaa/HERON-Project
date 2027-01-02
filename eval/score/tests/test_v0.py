import json
import os
import sys
import tempfile
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import scorecard as score  # noqa: E402
import statistics_of_rounds as stats  # noqa: E402
import v0_suite as v0  # noqa: E402


def run(outcome, seconds=2.0, cost=0.01):
    return {"outcome": outcome, "why": "", "all_tokens": 100, "seconds": seconds, "cost_usd": cost}


def round_of(passes, runs=3, **changes):
    tasks = []
    for i, p in enumerate(passes):
        tasks.append({
            "id": "j%02d" % (i + 1),
            "title": "Job",
            "area": "Files",
            "runs": [run("pass" if n < p else "fail") for n in range(runs)],
        })
    result = {
        "format": 1,
        "suite": "v0",
        "edition": "set1",
        "task_set": "set1",
        "model": "anthropic:claude-sonnet-5-6",
        "kind": "paid",
        "runs_per_task": runs,
        "complete": True,
        "spent_usd": 0.01 * runs * len(passes),
        "spent_tokens": 100 * runs * len(passes),
        "heron": {"commit": "a" * 40, "dirty": False, "binary_sha256": "b" * 64, "version": "0.4.2"},
        "budget": {"usd": 3.0, "tokens": None, "runs_per_task": runs},
        "tasks": tasks,
    }
    result.update(changes)
    return result


class Wilson(unittest.TestCase):
    def test_empty_sample_has_the_full_range(self):
        self.assertEqual(v0.wilson_interval(0, 0), (0.0, 0.0, 1.0))

    def test_prior_full_suite_matches_the_known_bounds(self):
        low, rate, high = v0.wilson_interval(135, 150)
        self.assertAlmostEqual(rate, 0.9)
        self.assertAlmostEqual(low, 0.841565, places=5)
        self.assertAlmostEqual(high, 0.938459, places=5)

    def test_the_existing_score_helper_uses_the_same_low_bound(self):
        result = {
            "tasks": [{"runs": [{"outcome": "pass"}] * 135 + [{"outcome": "fail"}] * 15}],
        }
        low, mid, high = stats.score(result)
        wlow, rate, whigh = v0.wilson_interval(135, 150)
        self.assertAlmostEqual(low, 100 * wlow, places=6)
        self.assertAlmostEqual(mid, 100 * rate, places=6)
        self.assertAlmostEqual(high, 100 * whigh, places=6)

    def test_more_passes_raise_the_lower_bound(self):
        self.assertGreater(v0.wilson_interval(70, 78)[0], v0.wilson_interval(69, 78)[0])


class Gate(unittest.TestCase):
    def test_a_higher_wilson_low_at_equal_budget_is_adopted(self):
        before = round_of([2] * 10)
        after = round_of([3] * 10)
        decision = v0.gate(before, after)
        self.assertTrue(decision["adopt"])
        self.assertGreater(decision["candidate"]["wilson_low"], decision["baseline"]["wilson_low"])

    def test_the_same_score_is_kept(self):
        same = round_of([2] * 10)
        decision = v0.gate(same, same)
        self.assertFalse(decision["adopt"])

    def test_a_lower_score_is_kept(self):
        decision = v0.gate(round_of([3] * 10), round_of([1] * 10))
        self.assertFalse(decision["adopt"])

    def test_unequal_budgets_are_not_adopted(self):
        before = round_of([2] * 10)
        after = round_of([3] * 10, budget={"usd": 6.0, "tokens": None, "runs_per_task": 3})
        decision = v0.gate(before, after)
        self.assertFalse(decision["adopt"])
        self.assertIn("budget", decision["reason"])

    def test_a_missing_budget_is_not_adopted(self):
        before = round_of([2] * 10, budget=None)
        after = round_of([3] * 10)
        self.assertFalse(v0.gate(before, after)["adopt"])

    def test_different_task_sets_are_not_adopted(self):
        after = round_of([3] * 10, task_set="other", edition="other")
        self.assertFalse(v0.gate(round_of([2] * 10), after)["adopt"])

    def test_build_score_records_cost_and_time_per_task(self):
        scored = v0.build_score(round_of([3, 3]))
        self.assertEqual(scored["passes"], 6)
        self.assertAlmostEqual(scored["cost_per_task"], 0.03)
        self.assertAlmostEqual(scored["seconds_per_task"], 6.0)


class TaskSet(unittest.TestCase):
    def test_the_suite_has_between_twenty_and_thirty_jobs(self):
        jobs = v0.load_jobs()
        self.assertGreaterEqual(len(jobs), 20)
        self.assertLessEqual(len(jobs), 30)
        self.assertEqual(v0.suite_problems(), [])

    def test_jobs_do_not_carry_pass_rules(self):
        self.assertFalse(v0.jobs_hold_answers())
        for job in v0.load_jobs():
            self.assertNotIn("pass", job)

    def test_the_version_hash_is_stable_and_changes_with_a_job(self):
        first = v0.task_set_version()
        self.assertEqual(first, v0.task_set_version())
        self.assertEqual(len(first), 12)
        jobs = v0.load_jobs()
        changed = [dict(jobs[0], prompt=jobs[0]["prompt"] + "!")] + jobs[1:]
        with mock.patch.object(v0, "load_jobs", lambda path=v0.JOBS: changed):
            self.assertNotEqual(first, v0.task_set_version())

    def test_heldout_checks_exist_for_every_job(self):
        keys = v0.load_keys()
        self.assertEqual(sorted(keys["tasks"]), sorted(j["id"] for j in v0.load_jobs()))


class LeakTripwire(unittest.TestCase):
    def test_the_canary_is_absent_from_agent_visible_files(self):
        v0.lock_heldout()
        self.assertEqual(v0.scan_leaks(), [])
        self.assertTrue(v0.heldout_is_locked())

    def test_the_canary_in_a_prompt_or_diff_is_found(self):
        canary = v0.canary_of()
        self.assertTrue(v0.leaks_in("please use " + canary, canary))
        found = v0.scan_leaks(texts=["clean prompt", "diff adds " + canary], paths=[], canary=canary)
        self.assertEqual(found, ["text[1]"])

    def test_a_planted_canary_in_a_visible_file_fails_the_scan(self):
        canary = v0.canary_of()
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = os.path.join(folder.name, "prompt.txt")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("hello " + canary)
        self.assertEqual(v0.scan_leaks(paths=[path], canary=canary), [path])

    def test_heldout_keys_are_not_on_the_visible_path_list(self):
        visible = set(v0.visible_paths())
        self.assertNotIn(v0.KEYS, visible)
        self.assertTrue(all(not p.startswith(v0.HELDOUT) for p in visible))


class Estimate(unittest.TestCase):
    def test_the_dry_run_uses_prior_numbers_and_scales_with_runs(self):
        prior = v0.load_prior()
        one = v0.estimate_from_prior(prior, 1)
        three = v0.estimate_from_prior(prior, 3)
        jobs = v0.load_jobs()
        self.assertEqual(one["jobs"], len(jobs))
        self.assertEqual(three["tokens"], sum(prior["tasks"][j["id"]]["all_tokens"] for j in jobs))
        self.assertAlmostEqual(three["cost_usd"], round(sum(prior["tasks"][j["id"]]["cost_usd"] for j in jobs), 4))
        self.assertAlmostEqual(three["seconds"], round(sum(prior["tasks"][j["id"]]["seconds"] for j in jobs), 1))
        self.assertEqual(one["tokens"], int(round(three["tokens"] / 3)))
        self.assertGreater(three["seconds"], 0)
        self.assertIn("No model was called", v0.format_estimate(three))

    def test_estimate_command_prints_cost_without_calling_a_model(self):
        opts = types.SimpleNamespace(suite="v0", model=["anthropic:claude-sonnet-5-6"], runs=3, from_prior=None)
        with mock.patch("builtins.print") as printed:
            self.assertEqual(score.command_estimate(opts), 0)
        text = "\n".join(str(c.args[0]) for c in printed.call_args_list)
        self.assertIn("dry-run estimate", text)
        self.assertIn("No model was called", text)
        self.assertIn("$", text)


class Commands(unittest.TestCase):
    def test_check_suite_v0_passes(self):
        done = __import__("subprocess").run(
            [sys.executable, "-I", os.path.join(score.HERE, "scorecard.py"), "check", "--suite", "v0"],
            capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("v0", done.stdout)

    def test_gate_command_prints_keep_or_adopt(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        before = os.path.join(folder.name, "before.json")
        after = os.path.join(folder.name, "after.json")
        with open(before, "w", encoding="utf-8") as handle:
            json.dump(round_of([2] * 8), handle)
        with open(after, "w", encoding="utf-8") as handle:
            json.dump(round_of([3] * 8), handle)
        opts = types.SimpleNamespace(before=before, after=after)
        with mock.patch("builtins.print") as printed:
            self.assertEqual(score.command_gate(opts), 0)
        text = "\n".join(str(c.args[0]) for c in printed.call_args_list)
        self.assertTrue(text.startswith("ADOPT"))


if __name__ == "__main__":
    unittest.main()
