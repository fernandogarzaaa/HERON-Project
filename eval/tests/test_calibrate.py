import json
import os
import sys
import tempfile
import unittest
from unittest import mock

EVAL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, EVAL)

import calibrate  # noqa: E402
import diff_eval  # noqa: E402


class CalibrateTests(unittest.TestCase):
    def test_malformed_labels_fail_without_echoing_item_contents(self):
        for item in (None, [], "sample", {"item_id": "sample", "human": True}):
            with self.subTest(item=item), self.assertRaises(SystemExit) as error:
                calibrate.load_items([item])
            self.assertNotIn("sample", str(error.exception))

    def test_empty_labels_are_not_a_perfect_score(self):
        with self.assertRaises(SystemExit):
            calibrate.calibrate(calibrate.load_items([]))

    def test_a_single_class_has_no_chance_corrected_agreement(self):
        for verdict in (True, False):
            report = calibrate.calibrate([(verdict, verdict)])
            self.assertEqual(report["agreement"], 1)
            self.assertIsNone(report["kappa"])
        self.assertEqual(calibrate.calibrate([(True, True), (False, False)])["kappa"], 1)

    def test_worked_table(self):
        pairs = [
            (True, True), (True, True), (True, True), (True, False),
            (False, False), (False, False), (False, False), (False, True),
        ]
        report = calibrate.calibrate(pairs)
        self.assertEqual(report["n"], 8)
        self.assertAlmostEqual(report["agreement"], 0.75)
        self.assertAlmostEqual(report["precision"], 0.75)
        self.assertAlmostEqual(report["recall"], 0.75)
        self.assertAlmostEqual(report["kappa"], 0.5)
        self.assertEqual(report["confusion"], {"tp": 3, "tn": 3, "fp": 1, "fn": 1})

    def test_cli_reads_pass_fail_words(self):
        labels = [
            {"id": "a", "expected": "pass", "judge": True},
            {"id": "b", "expected": {"pass": False}, "judge_pass": False},
        ]
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump(labels, f)
            path = f.name
        try:
            self.assertEqual(calibrate.main(["calibrate.py", path]), 0)
        finally:
            os.unlink(path)


class DiffTests(unittest.TestCase):
    def test_partial_comparisons_keep_the_unmatched_rows_visible(self):
        baseline = diff_eval.items_of({"tasks": [
            {"id": "same", "runs": [{"pass": True}]},
            {"id": "old", "runs": [{"pass": False}]},
            {"id": "missing", "runs": [{"pass": False, "error": "not recorded"}]},
        ]})
        candidate = diff_eval.items_of({"results": [
            {"item_id": "same#0", "passed": True},
            {"item_id": "new#0", "passed": False},
            {"item_id": "missing#0", "passed": True},
        ]})
        report = diff_eval.diff(baseline, candidate)
        self.assertEqual(report["unchanged"], 1)
        self.assertEqual(report["improvements"], [])
        self.assertEqual(report["regressions"], [])
        self.assertEqual(report["baseline_only"], ["old#0"])
        self.assertEqual(report["candidate_only"], ["new#0"])
        self.assertEqual(report["unscored"], ["missing#0"])

    def test_empty_or_disjoint_results_cannot_claim_no_regressions(self):
        for candidate in ({}, {"other": True}, {"missing": True}):
            with self.subTest(candidate=candidate), self.assertRaises(SystemExit):
                diff_eval.diff({"present": True, "missing": None}, candidate)

    def test_malformed_summaries_do_not_invent_ids_or_verdicts(self):
        for doc in (
            None, {"results": None}, {"tasks": [None]}, {"tasks": [{"id": "t", "runs": [None]}]},
            {"tasks": [{"runs": [{"pass": True}]}]}, {"tasks": [{"id": " ", "runs": [{"pass": True}]}]},
            {"tasks": [{"id": "a"}]}, {"results": [{"item_id": "a"}]},
        ):
            with self.subTest(doc=doc), self.assertRaises(SystemExit):
                diff_eval.items_of(doc)

    def test_ambiguous_eval_ids_are_rejected(self):
        for bad in ("", "  ", "[REDACTED]", None, 1):
            with self.subTest(bad=bad), self.assertRaises(SystemExit):
                diff_eval.items_of({"results": [{"item_id": bad, "passed": True}]})
        with self.assertRaises(SystemExit):
            diff_eval.items_of({"results": [{"item_id": "a", "passed": False}, {"item_id": "a", "passed": True}]})
        with self.assertRaises(SystemExit):
            diff_eval.items_of({"tasks": [{"id": "a", "runs": [{"pass": True}]}] * 2})

    def test_a_string_is_not_a_passing_verdict(self):
        with self.assertRaises(SystemExit):
            diff_eval.items_of({"results": [{"item_id": "a", "passed": "false"}]})
        with self.assertRaises(SystemExit):
            diff_eval.items_of({"tasks": [{"id": "a", "runs": [{"pass": "false"}]}]})

    def test_regression_and_improvement(self):
        baseline = {"results": [{"item_id": "a", "passed": True}, {"item_id": "b", "passed": False}]}
        candidate = {"results": [{"item_id": "a", "passed": False}, {"item_id": "b", "passed": True}]}
        report = diff_eval.diff(diff_eval.items_of(baseline), diff_eval.items_of(candidate))
        self.assertEqual([r["item_id"] for r in report["regressions"]], ["a"])
        self.assertEqual([r["item_id"] for r in report["improvements"]], ["b"])

    def test_schema1_summary(self):
        summary = {"tasks": [{"id": "t01", "runs": [{"pass": True}, {"pass": False}]}]}
        items = diff_eval.items_of(summary)
        self.assertEqual(items, {"t01#0": True, "t01#1": False})

    def runs(self, *runs):
        return diff_eval.items_of({"tasks": [{"id": "t01", "runs": [dict(zip(("run", "pass"), r)) for r in runs]}]})

    def test_numbered_runs_are_matched_by_their_number(self):
        baseline = self.runs((1, False), (2, True), (3, True))
        self.assertEqual(baseline, {"t01#0": False, "t01#1": True, "t01#2": True})
        self.assertEqual(diff_eval.diff(baseline, self.runs((3, True), (1, False), (2, True)))["unchanged"], 3)
        missing_middle = diff_eval.diff(baseline, self.runs((1, False), (3, True)))
        self.assertEqual((missing_middle["unchanged"], missing_middle["baseline_only"]), (2, ["t01#1"]))
        only_second = diff_eval.diff(baseline, self.runs((2, False)))
        self.assertEqual([r["item_id"] for r in only_second["regressions"]], ["t01#1"])
        for bad in ([(1, True), (1, False)], [(0, True)], [("1", True)], [(True, True)]):
            with self.subTest(bad=bad), self.assertRaises(SystemExit):
                self.runs(*bad)

    def test_strict_fails_when_the_candidate_lacks_a_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            paths = [os.path.join(tmp, name) for name in ("baseline.json", "candidate.json")]
            for path, count in zip(paths, (2, 1)):
                with open(path, "w") as handle:
                    json.dump({"tasks": [{"id": "t01", "runs": [{"run": n + 1, "pass": True} for n in range(count)]}]}, handle)
            with mock.patch("builtins.print"):
                self.assertEqual(diff_eval.main(["diff_eval.py", *paths]), 0)
                self.assertEqual(diff_eval.main(["diff_eval.py", "--strict", *paths]), 2)
                self.assertEqual(diff_eval.main(["diff_eval.py", "--strict", paths[1], paths[0]]), 0)


if __name__ == "__main__":
    unittest.main()
