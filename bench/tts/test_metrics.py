"""Offline checks for the TTS timing math. No weights and no network."""

from __future__ import annotations

import unittest

from metrics import audio_seconds, median, real_time_factor, times_realtime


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
