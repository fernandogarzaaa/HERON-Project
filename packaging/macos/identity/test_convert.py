"""The accept or refuse step of convert.py, with made-up scores. Needs numpy; no model and no Mac tools."""

import contextlib
import io
import os
import sys
import tempfile
import unittest
from unittest import mock

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import convert  # noqa: E402

GOOD = [1.0] * convert.PARITY_INPUTS


class AcceptTest(unittest.TestCase):
    def run_with(self, face_scores=GOOD, voice_scores=GOOD, dim=256, expected=0.5):
        """Whether convert.py accepted, and whether it wrote the reference file."""
        face = {"onnx_output_shape": [1, 128], "embedding_dim": 128, "cosines": face_scores, "reference": {"expected": [expected]}}
        voice = {"embedding_dim": dim, "cosines": voice_scores, "mean": [0.1], "reference": {"expected": [0.5]}}
        with tempfile.TemporaryDirectory() as folder:
            reference = os.path.join(folder, "reference.json")
            argv = ["convert.py", "--face", "f", "--voice", "v", "--speech", "s", "--out", folder, "--reference-out", reference]
            with mock.patch.object(convert, "check_pin"), mock.patch.object(convert, "convert_face", return_value=face), \
                    mock.patch.object(convert, "convert_voice", return_value=voice), mock.patch.object(sys, "argv", argv), \
                    contextlib.redirect_stdout(io.StringIO()):
                try:
                    convert.main()
                    return True, os.path.exists(reference)
                except SystemExit:
                    return False, os.path.exists(reference)

    def test_good_models_are_accepted(self):
        self.assertEqual(self.run_with(), (True, True))

    def test_one_bad_sample_refuses_the_models_and_keeps_the_old_reference(self):
        for bad in (float("nan"), float("inf"), 0.5):
            for at in (0, 25, convert.PARITY_INPUTS - 1):
                scores = list(GOOD)
                scores[at] = bad
                with self.subTest(bad=bad, at=at):
                    self.assertEqual(self.run_with(face_scores=scores), (False, False))
                    self.assertEqual(self.run_with(voice_scores=scores), (False, False))
        self.assertEqual(self.run_with(voice_scores=GOOD[1:]), (False, False), "a sample is missing")
        self.assertEqual(self.run_with(dim=128), (False, False), "the wrong size")
        self.assertEqual(self.run_with(expected=float("nan")), (False, False), "the reference is not a number")

    def test_an_empty_embedding_has_no_likeness(self):
        with np.errstate(all="raise"):
            self.assertEqual(convert.cosine([0.0, 0.0], [1.0, 0.0]), 0.0)
        self.assertAlmostEqual(convert.cosine([1.0, 2.0], [2.0, 4.0]), 1.0)


if __name__ == "__main__":
    unittest.main()
