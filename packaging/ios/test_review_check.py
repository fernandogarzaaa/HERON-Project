"""python3 -m unittest discover -s packaging/ios"""
import shutil
import tempfile
import unittest
from pathlib import Path

import review_check as rc


class ReviewCheck(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        for folder in rc.CODE:
            shutil.copytree(rc.ROOT / folder, self.root / folder)

    def swift(self, line):
        (self.root / rc.CODE[1] / "HeronPhone/Extra.swift").write_text(line + "\n", encoding="utf-8")
        return rc.check(self.root)

    def test_the_app_as_it_is(self):
        self.assertEqual(rc.check(self.root), [])

    def test_the_car_gets_one_more_right_and_no_other(self):
        usual, car = (rc.plist(rc.ROOT / rc.APP / f"{name}.entitlements") for name in ("Heron", "HeronCar"))
        self.assertTrue(car.pop("com.apple.developer.carplay-voice-based-conversation"))
        self.assertEqual(car, usual)

    def test_no_privacy_file(self):
        (self.root / rc.APP / "App/PrivacyInfo.xcprivacy").unlink()
        self.assertIn("PrivacyInfo.xcprivacy is missing", rc.check(self.root)[0])

    def test_what_a_line_of_code_can_break(self):
        for line, rule in {
            "let up = ProcessInfo.processInfo.systemUptime": "SystemBootTime",
            "let places = CLLocationManager()": "NSLocationWhenInUseUsageDescription",
            'let words = "Heron costs $50"': "3.1.1",
            'let words = "Coming soon"': "2.1",
        }.items():
            found = self.swift(line)
            self.assertEqual(len(found), 1, (line, found))
            self.assertIn(rule, found[0])

    def test_comments_and_agents_words_are_fine(self):
        self.assertEqual(self.swift("// TODO: costs $50, see systemUptime\nlet file = \"alphabet.txt\""), [])

    def test_a_permission_nobody_uses(self):
        path = self.root / rc.APP / "Info.plist"
        path.write_text(path.read_text().replace("<key>NSCameraUsageDescription</key>", "<key>NSContactsUsageDescription</key>\n\t<string>Heron looks up the people you name in a job.</string>\n\t<key>NSCameraUsageDescription</key>"))
        self.assertIn("nothing in the app uses it", rc.check(self.root)[0])


if __name__ == "__main__":
    unittest.main()
