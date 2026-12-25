#!/usr/bin/env python3
"""Look for what would get the iPhone app refused by Apple, before it is uploaded.

    python3 packaging/ios/review_check.py            the code (this runs on every pull request)
    python3 packaging/ios/review_check.py --upload   also the pages online, and the list for people in docs/app-review.md

It can't promise a yes from Apple. What a scan can't see is in docs/app-review.md.
"""
import argparse
import plistlib
import re
import struct
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = Path("ios/Heron")
# Every folder whose Swift ends up in the app.
CODE = [Path("ios/Heron"), Path("ios/HeronPhone/Sources"), Path("shared/HeronAvatar/Sources")]

# https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api
REASONS = {
    "NSPrivacyAccessedAPICategoryUserDefaults": r"\bUserDefaults\b|@AppStorage\b|\bNSUserDefaults\b",
    "NSPrivacyAccessedAPICategorySystemBootTime": r"\bsystemUptime\b|\bmach_absolute_time\b",
    "NSPrivacyAccessedAPICategoryDiskSpace": r"\bvolumeAvailableCapacity|\bvolumeTotalCapacity|\bsystemFreeSize\b|\bsystemSize\b|\bstatv?fs\b",
    "NSPrivacyAccessedAPICategoryFileTimestamp": r"\bcreationDate(Key)?\b|\bmodificationDate(Key)?\b|\bcontentModificationDate(Key)?\b|\b[fl]?stat\(|\bgetattrlist",
    "NSPrivacyAccessedAPICategoryActiveKeyboards": r"\bactiveInputModes\b",
}
# What the app touches, and the sentence iOS shows when it asks. Without the sentence iOS ends the app.
PURPOSES = {
    "NSCameraUsageDescription": r"\bDataScannerViewController\b|\bAVCaptureDevice\b|sourceType\s*=\s*\.camera",
    "NSMicrophoneUsageDescription": r"\brequestRecordPermission\b|\bAVAudioRecorder\b",
    "NSSpeechRecognitionUsageDescription": r"\bSFSpeechRecognizer\b",
    "NSFaceIDUsageDescription": r"\bLAContext\b",
    "NSLocationWhenInUseUsageDescription": r"\bCLLocationManager\b",
    "NSContactsUsageDescription": r"\bCNContactStore\b",
    "NSCalendarsFullAccessUsageDescription": r"\brequestFullAccessToEvents\b",
    "NSRemindersFullAccessUsageDescription": r"\brequestFullAccessToReminders\b",
    "NSLocationAlwaysAndWhenInUseUsageDescription": r"\brequestAlwaysAuthorization\b",
    "NSPhotoLibraryUsageDescription": r"\bPHPhotoLibrary\b",
    "NSUserTrackingUsageDescription": r"\bATTrackingManager\b",
}
UNFINISHED = r"lorem ipsum|\bcoming soon\b|\bnot there yet\b|\bplaceholder\b|\b(TODO|FIXME)\b|\bbeta\b"
# "$1" and "\\($0)" are Swift, so a dollar price needs two digits or cents.
SELLING = r"\$\d{2}|\$\d\.\d|[€£₱]\s?\d|\b(buy|purchase)\b|\blicen[cs]e key\b"
OTHER_STORES = r"\bandroid\b|\bgoogle play\b"


def strings(code):
    """The texts in a Swift file, with their line. Comments are left out."""
    for number, line in enumerate(code.splitlines(), 1):
        for found in re.finditer(r'"((?:[^"\\]|\\.)*)"|//.*', line):
            if found.group(1):
                yield number, found.group(1)


def without_comments(code):
    return re.sub(r'("(?:[^"\\\n]|\\.)*")|//[^\n]*', lambda m: m.group(1) or "", code)


def plist(path):
    with open(path, "rb") as file:
        return plistlib.load(file)


def check(root):
    problems = []

    def bad(rule, what):
        problems.append(f"{rule}: {what}")

    files = [p for folder in CODE for p in sorted((root / folder).rglob("*.swift"))]
    if not files:
        return ["The iPhone app's code was not found, so nothing was checked."]
    texts = {p.relative_to(root): p.read_text(encoding="utf-8") for p in files}
    code = "\n".join(map(without_comments, texts.values()))

    # Upload: Apple's server refuses an app that uses these without saying why.
    manifest = root / APP / "App/PrivacyInfo.xcprivacy"
    if not manifest.exists():
        bad("Upload", f"{APP}/App/PrivacyInfo.xcprivacy is missing")
    else:
        said = plist(manifest)
        given = {e["NSPrivacyAccessedAPIType"]: e.get("NSPrivacyAccessedAPITypeReasons") for e in said.get("NSPrivacyAccessedAPITypes", [])}
        for kind, pattern in REASONS.items():
            if re.search(pattern, code) and not given.get(kind):
                bad("Upload", f"the app uses {kind.removeprefix('NSPrivacyAccessedAPICategory')}, and PrivacyInfo.xcprivacy gives no reason for it")
        if said.get("NSPrivacyTracking") is not False:
            bad("5.1.2", "PrivacyInfo.xcprivacy must say that Heron doesn't track")
        if "PushRelay" in code and not any(d.get("NSPrivacyCollectedDataType") == "NSPrivacyCollectedDataTypeDeviceID" for d in said.get("NSPrivacyCollectedDataTypes", [])):
            bad("5.1.2", "the notification address goes to the relay, and PrivacyInfo.xcprivacy doesn't list it")

    info = plist(root / APP / "Info.plist")
    for key, pattern in PURPOSES.items():
        used = re.search(pattern, code)
        words = info.get(key, "")
        if used and len(words) < 40:
            bad("5.1.1(ii)", f"{key} is missing or too short to say what it is for")
        if words and not used:
            bad("5.1.1(iii)", f"{key} is in Info.plist, and nothing in the app uses it")
    # The Watch asks its own question for its own microphone.
    watch = "\n".join(file.read_text(encoding="utf-8") for file in sorted((root / APP / "Watch").glob("*.swift")))
    if re.search(PURPOSES["NSMicrophoneUsageDescription"], watch) and len(plist(root / APP / "Watch-Info.plist").get("NSMicrophoneUsageDescription", "")) < 40:
        bad("5.1.1(ii)", "NSMicrophoneUsageDescription is missing for the Watch, or too short to say what it is for")
    if "ITSAppUsesNonExemptEncryption" not in info:
        bad("Upload", "Info.plist doesn't answer the encryption question")

    settings = (root / APP / "Signing.xcconfig").read_text(encoding="utf-8")
    name = re.search(r"^APP_NAME\s*=\s*(.+)$", settings, re.M)
    if not name or len(name.group(1).strip()) > 30:
        bad("2.3.7", "the name is missing or longer than 30 characters")

    icon = root / APP / "App/Assets.xcassets/AppIcon.appiconset/icon.png"
    head = icon.read_bytes()[:26] if icon.exists() else b""
    if len(head) < 26 or struct.unpack(">II", head[16:24]) != (1024, 1024) or head[25] in (4, 6):
        bad("Upload", "the icon must be 1024 by 1024 without transparency")

    for path, text in texts.items():
        for line, words in strings(text):
            where = f"{path}:{line}"
            if re.search(UNFINISHED, words, re.I):
                bad("2.1", f"{where} reads as unfinished: {words!r}")
            if re.search(SELLING, words, re.I):
                bad("3.1.1", f"{where} talks about buying, and Heron is free: {words!r}")
            if re.search(OTHER_STORES, words, re.I):
                bad("2.3.10", f"{where} names another platform: {words!r}")

    for page in ("privacy", "help"):
        if not pages(code).get(page):
            bad("5.1.1(i)" if page == "privacy" else "1.5", f"the app has no link to its {page} page")
        elif not re.search(rf"\bWeb\.{page}\b", code):
            bad("5.1.1(i)" if page == "privacy" else "1.5", f"no screen shows the {page} link")
    if "stopAI()" not in code.replace("func stopAI()", ""):
        bad("5.1.1(ii)", "the yes to an outside AI can't be taken back in the app")
    return problems


def pages(code):
    return dict(re.findall(r'static let (privacy|help) = URL\(string: "(https://[^"]+)"\)', code))


def check_online(root):
    problems = []
    code = "\n".join(p.read_text(encoding="utf-8") for p in (root / CODE[1]).rglob("*.swift"))
    for name, url in pages(code).items():
        try:
            with urllib.request.urlopen(url, timeout=20) as answer:
                text = re.sub(r"<[^>]+>", " ", answer.read().decode("utf-8", "replace"))
        except OSError as error:
            problems.append(f"2.1: {url} can't be opened ({error})")
            continue
        if "iPhone" not in text:
            problems.append(f"5.1.1(i): {url} doesn't mention the iPhone app")
        if re.search(r"[$€£₱]\s?\d|\bbuy now\b", text, re.I):
            problems.append(f"2.3: the {name} page the app opens shows a price, and Heron is free")
    return problems


def open_items(root):
    text = (root / "docs/app-review.md").read_text(encoding="utf-8")
    return re.findall(r"^- \[ \] (.+)$", text, re.M)


def main():
    ask = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ask.add_argument("--upload", action="store_true", help="also check the pages online and the list for people")
    ask.add_argument("--root", type=Path, default=ROOT)
    options = ask.parse_args()
    problems = check(options.root)
    if options.upload:
        problems += check_online(options.root)
        problems += [f"Still to do: {item}" for item in open_items(options.root)]
    for problem in problems:
        print(f"- {problem}")
    if problems:
        print(f"\n{len(problems)} to fix before the iPhone app goes to Apple.")
        return 1
    print("Nothing found that Apple would refuse. " + ("" if options.upload else "Before an upload, run this with --upload."))
    return 0


if __name__ == "__main__":
    sys.exit(main())
