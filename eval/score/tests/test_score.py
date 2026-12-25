import json
import os
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import report  # noqa: E402
import scorecard as score  # noqa: E402
import scripted_model  # noqa: E402
import statistics_of_rounds as stats  # noqa: E402


def task(tid, passed, runs=3, area="Files"):
    return {"id": tid, "title": "Task " + tid, "area": area, "runs": [
        {"run": n + 1, "outcome": "pass" if n < passed else "fail", "why": "", "all_tokens": 100, "seconds": 2.0} for n in range(runs)]}


def round_of(*passed, **changes):
    result = {"format": 1, "edition": "e", "model": "claude-cli", "kind": "subscription", "axiom": "on", "runs_per_task": 3, "complete": True,
              "started": "2026-12-25T10:00:00Z", "spent_usd": 0.0, "spent_tokens": 0,
              "heron": {"commit": "a" * 40, "dirty": False, "binary_sha256": "b" * 64, "version": "0.4.2"},
              "tasks": [task("t%02d" % (n + 1), p) for n, p in enumerate(passed)]}
    return dict(result, **changes)


class Tasks(unittest.TestCase):
    def test_the_fifty_tasks_are_sound(self):
        self.assertEqual(score.task_problems(), [])

    def test_an_edition_is_stable_and_changes_with_a_task(self):
        first = score.edition()
        self.assertEqual(first, score.edition())
        real = score.load_tasks
        with mock.patch.object(score, "load_tasks", lambda path: [dict(t, prompt=t["prompt"] + "!") for t in real(path)]):
            self.assertNotEqual(first, score.edition())

    def test_the_rehearsal_the_estimate_uses_is_of_this_edition(self):
        with open(score.REHEARSAL, encoding="utf-8") as handle:
            self.assertEqual(json.load(handle)["edition"], score.edition(), "run `bash eval/score.sh rehearse --save`")


class Models(unittest.TestCase):
    def test_a_paid_model_costs_and_a_subscription_does_not(self):
        paid = score.Model("anthropic:model", {"input": 4, "output": 20, "read": 0.4})
        self.assertAlmostEqual(paid.cost(1_000_000, 500_000, 100_000), 2 + 0.2 + 2)
        self.assertIsNone(score.Model("claude-cli").cost(10, 0, 10))

    def test_unknown_and_remote_models_are_refused(self):
        for spec in ("nonesuch", "openai", "local:m@http://example.com/v1", "local:m@http://localhost.example.com:1/v1", "local:m"):
            with self.assertRaises(score.Usage, msg=spec):
                score.Model(spec)

    def test_the_services_match_the_presets_in_the_rust_source(self):
        with open(os.path.join(score.REPO, "src", "accounts.rs"), encoding="utf-8") as handle:
            source = handle.read()
        for service, (_, base_url, _) in score.SERVICES.items():
            self.assertIn('"%s"' % base_url, source, service)

    def test_the_model_that_is_asked_is_the_only_one_that_may_answer(self):
        text = score.config_text("/w", score.Model("claude-cli").llm, "off")
        self.assertIn("switch_accounts = false", text)
        self.assertIn("fallback_models = []", text)
        self.assertIn("[axiom]\nenabled = false", text)


class Limits(unittest.TestCase):
    def refused(self, *argv, **env):
        with mock.patch.dict(os.environ, env), tempfile.TemporaryDirectory() as out:
            opts = score.parse_args(["run", "--out", out, *argv])
            with self.assertRaises(score.Usage) as caught:
                score.command_run(opts)
            return str(caught.exception)

    def test_nothing_runs_without_a_limit(self):
        self.assertIn("--limit-tokens", self.refused("--model", "claude-cli"))
        self.assertIn("--limit-usd", self.refused("--model", "openai:gpt-6.2-sol", OPENAI_API_KEY="k"))

    def test_a_model_without_a_price_is_refused(self):
        self.assertIn("--price", self.refused("--model", "openai:new-model", "--limit-usd", "5", OPENAI_API_KEY="k"))

    def test_the_installed_app_is_refused(self):
        with tempfile.TemporaryDirectory() as root:
            binary = os.path.join(root, "Heron.app", "Contents", "MacOS", "heron")
            os.makedirs(os.path.dirname(binary))
            open(binary, "w").close()
            link = os.path.join(root, "heron")
            os.symlink(binary, link)
            for path in (binary, link):
                with self.assertRaises(score.Usage):
                    score.choose_binary(types.SimpleNamespace(heron_bin=path, ref=None))


class Rounds(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = os.path.join(folder.name, "score.json")
        self.opts = types.SimpleNamespace(out=folder.name, runs=2, axiom="on", limit_usd=1.0, limit_tokens=None)
        self.model = score.Model("openai:x", {"input": 1, "output": 1})
        self.tasks = [{"id": "t01", "title": "One", "area": "Files"}, {"id": "t02", "title": "Two", "area": "Files"}]
        self.about = {"commit": "c", "dirty": False, "binary_sha256": "s", "version": "1"}
        self.asked = []

    def go(self, outcomes, cost=0.1, stop=False):
        result = score.continue_round(self.path, score.new_round(self.opts, self.model, self.about, self.tasks))
        outcomes = iter(outcomes)

        def run(task, binary, model, folder, axiom, dollars_left):
            self.asked.append((task["id"], round(dollars_left, 2)))
            outcome = next(outcomes)
            return {"outcome": outcome, "why": "", "cost_usd": cost, "all_tokens": 10, "stop": stop and outcome == "unmeasured"}

        with mock.patch("builtins.print"):
            return result, score.do_round(result, self.path, self.tasks, "heron", self.model, self.opts, run)

    def test_every_task_runs_once_before_any_runs_twice(self):
        result, stopped = self.go(["pass", "fail", "pass", "pass"])
        self.assertIsNone(stopped)
        self.assertEqual([a[0] for a in self.asked], ["t01", "t02", "t01", "t02"])
        self.assertTrue(result["complete"])
        self.assertAlmostEqual(result["spent_usd"], 0.4)

    def test_a_failed_run_is_never_repeated_but_an_unmeasured_one_is(self):
        result, _ = self.go(["fail", "unmeasured", "pass", "pass", "pass"])
        self.assertEqual([a[0] for a in self.asked], ["t01", "t02", "t02", "t01", "t02"])
        self.assertEqual(result["tasks"][1]["runs"][0]["attempts"], 2)
        self.assertAlmostEqual(result["spent_usd"], 0.5, msg="the attempt that was not measured was paid for too")

    def test_the_round_stops_at_its_limit_and_goes_on_from_there(self):
        result, stopped = self.go(["pass", "pass"], cost=0.5)
        self.assertIn("$1.00", stopped)
        self.assertFalse(result["complete"])
        self.assertEqual(self.asked, [("t01", 1.0), ("t02", 0.5)])
        _, stopped = self.go([])
        self.assertIn("$1.00", stopped, "what was spent before counts")
        self.opts.limit_usd = 2.0
        result, stopped = self.go(["pass", "pass"], cost=0.5)
        self.assertIsNone(stopped)
        self.assertTrue(result["complete"])
        self.assertEqual(self.asked[2:], [("t01", 1.0), ("t02", 0.5)])

    def test_a_provider_limit_stops_the_round_at_once(self):
        _, stopped = self.go(["pass", "unmeasured"], stop=True)
        self.assertIn("limit", stopped)
        self.assertEqual(len(self.asked), 2)

    def test_two_unmeasured_tasks_in_a_row_stop_the_round(self):
        _, stopped = self.go(["unmeasured"] * 4)
        self.assertIn("two tasks in a row", stopped)

    def test_another_build_cannot_continue_a_round(self):
        self.go(["pass"] * 4)
        self.about = dict(self.about, binary_sha256="other")
        with self.assertRaises(score.Usage):
            self.go([])


class Statistics(unittest.TestCase):
    def test_the_score_is_the_share_of_measured_runs(self):
        result = round_of(3, 0)
        result["tasks"][0]["runs"].append({"run": 4, "outcome": "unmeasured"})
        low, mid, high = stats.score(result)
        self.assertEqual(mid, 50)
        self.assertTrue(0 < low < 50 < high < 100)

    def test_chance_is_exact(self):
        self.assertEqual(stats.chance_of([]), 1)
        self.assertEqual(stats.chance_of([0, 0]), 1)
        self.assertEqual(stats.chance_of([1] * 6), 2 / 64)
        self.assertEqual(stats.chance_of([3, 1]), 0.5)

    def test_a_clear_change_is_called_and_a_small_one_is_not(self):
        base = round_of(*[1] * 10)
        self.assertTrue(stats.verdict(base, round_of(*[3] * 10)).startswith("BETTER"))
        self.assertTrue(stats.verdict(base, round_of(*[0] * 10)).startswith("WORSE"))
        self.assertTrue(stats.verdict(base, round_of(3, *[1] * 9)).startswith("NO CLEAR DIFFERENCE"))
        self.assertTrue(stats.verdict(base, base).startswith("NO CLEAR DIFFERENCE"))


class Comparing(unittest.TestCase):
    def compare(self, before, after):
        with mock.patch.object(score, "load_round", {"a": before, "b": after}.get), mock.patch("builtins.print"):
            return score.command_compare(types.SimpleNamespace(before="a", after="b"))

    def test_rounds_that_do_not_compare_are_refused(self):
        self.assertEqual(self.compare(round_of(1), round_of(2)), 0)
        for other in (round_of(1, edition="other"), round_of(1, complete=False), round_of(1, 1)):
            with self.assertRaises(score.Usage):
                self.compare(round_of(1), other)


class Page(unittest.TestCase):
    def test_the_page_shows_every_round_and_escapes_names(self):
        page = report.page([round_of(3, 1), round_of(2, 2, model="local:<b>", complete=False)], stats)
        self.assertIn("local:&lt;b&gt;", page)
        self.assertNotIn("local:<b>", page)
        self.assertIn("Not complete", page)
        self.assertIn("1 of 3", page)


class Scripted(unittest.TestCase):
    def test_the_step_follows_from_the_conversation(self):
        names = {"web": "http://x"}
        body = {"tools": [{}], "messages": [{"role": "user"}]}
        self.assertEqual(scripted_model.answer("t08.good", body, names)[1][0]["args"], {"url": "http://x/facts.html"})
        body["messages"] += [{"role": "assistant"}, {"role": "tool"}]
        self.assertIn("HERON-ALPHA-7", scripted_model.answer("t08.good", body, names)[0])
        self.assertEqual(scripted_model.answer("t08.good", {"messages": []}, names), ("[]", []))


class CommandLine(unittest.TestCase):
    def test_check_passes_in_isolated_mode(self):
        done = subprocess.run([sys.executable, "-I", os.path.join(score.HERE, "scorecard.py"), "check"], capture_output=True, text=True, timeout=60)
        self.assertEqual((done.returncode, done.stderr), (0, ""))


if __name__ == "__main__":
    unittest.main()
