"""Offline checks for the TTS timing math. No weights and no network."""

from __future__ import annotations

import unittest

from metrics import audio_seconds, median, real_time_factor, times_realtime


class HarnessTest(unittest.TestCase):
    def test_empty_measurements_are_not_a_pass(self):
        from unittest import mock
        import harness
        with mock.patch.object(harness, "spawn", side_effect=AssertionError("unexpected worker")), \
                mock.patch.object(harness, "machine", return_value={}), mock.patch("builtins.print"):
            for args in (["--engines", ""], ["--thread-list", ""], ["--thread-list", "0"], ["--runs", "0"]):
                with self.subTest(args=args):
                    self.assertEqual(harness.main(args), 2)

    def test_a_run_without_words_is_refused_before_any_model_loads(self):
        import json
        import tempfile
        from pathlib import Path
        from unittest import mock
        import harness
        with tempfile.TemporaryDirectory() as folder:
            texts = Path(folder) / "texts.json"
            for payload in ({"texts": []}, {"texts": [{"id": "a", "text": "Hi."}, {"id": "b", "text": " "}]}, {}):
                texts.write_text(json.dumps(payload), encoding="utf-8")
                measured = {"measured": True}
                with self.subTest(payload=payload), mock.patch.object(harness, "spawn", return_value=measured) as spawn, \
                        mock.patch.object(harness, "machine", return_value={}), mock.patch("builtins.print"):
                    self.assertEqual(harness.main(["--texts", str(texts)]), 2)
                    spawn.assert_not_called()
                    # The language model alone speaks no text.
                    self.assertEqual(harness.main(["--texts", str(texts), "--engines", "zonos-lm"]), 0)

    def test_unsupported_memory_counters_are_explicitly_missing(self):
        from unittest import mock
        import harness
        with mock.patch.object(harness, "read_vm_kib", return_value=None):
            with harness.PeakRss() as peak:
                self.assertIsNone(peak.peak_kib)
        with mock.patch.object(harness, "read_vm_kib", return_value=72):
            with harness.PeakRss() as peak:
                self.assertEqual(peak.peak_kib, 72)

class RealTimeFactorTest(unittest.TestCase):
    def test_faster_than_realtime_is_below_one(self) -> None:
        # 0.5 s of compute for 2 s of audio.
        self.assertAlmostEqual(real_time_factor(0.5, 2.0), 0.25)

    def test_slower_than_realtime_is_above_one(self) -> None:
        # The one-thread claim is "slower than real time", which is RTF > 1.
        self.assertGreater(real_time_factor(1.93, 1.0), 1.0)

    def test_inverse_is_times_realtime(self) -> None:
        rtf = real_time_factor(2.0, 1.0)
        self.assertAlmostEqual(times_realtime(rtf), 0.5)

    def test_audio_seconds_uses_the_sample_rate(self) -> None:
        self.assertAlmostEqual(audio_seconds(24000, 24000), 1.0)

    def test_median_picks_the_middle_run(self) -> None:
        self.assertEqual(median([3.0, 1.0, 2.0]), 2.0)

    def test_empty_audio_is_rejected(self) -> None:
        with self.assertRaises(ValueError):
            real_time_factor(1.0, 0.0)


if __name__ == "__main__":
    unittest.main()
