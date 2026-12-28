"""Offline release check for the Jekyll site. Run with Python 3 and Ruby's standard library."""
import fnmatch
import html
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import subprocess
import unittest
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[2]
DOCS = ROOT / "docs"
COST_DISCLOSURES = {
    "free": (
        "AI use runs on your own account",
        "Heron comes with no AI credits.",
        "You connect your own account or key from an AI provider, and its prices and limits apply.",
    ),
    "terms": ("AI usage runs on your own account with the provider, and no AI credits come with Heron.",),
}


def published_files():
    settings = json.loads(subprocess.check_output([
        "ruby", "-rjson", "-ryaml", "-e", "puts JSON.generate(YAML.safe_load(STDIN.read))"
    ], input=(DOCS / "_config.yml").read_bytes()))
    if settings.get("include") or (DOCS / ".nojekyll").exists():
        raise ValueError("Review the Pages build before adding publication overrides")
    patterns = settings["exclude"]
    for path in DOCS.rglob("*"):
        rel = path.relative_to(DOCS)
        if any(fnmatch.fnmatchcase(rel.parts[0], pattern) for pattern in patterns):
            continue
        if path.is_symlink():
            raise ValueError("The site should contain only local files")
        if path.is_file() and rel.name != "_config.yml":
            yield rel.as_posix()


class Page(HTMLParser):
    def __init__(self, source):
        super().__init__()
        self.ids = set()
        self.links = []
        self.text = []
        self.sections = {}
        self.section = None
        self.in_body = False
        self.skip = 0
        self.feed(source)
        self.close()

    def handle_starttag(self, tag, attrs):
        if tag == "body":
            self.in_body = True
        if tag == "section":
            self.section = dict(attrs).get("id")
            if self.section:
                self.sections[self.section] = []
        if tag in ("script", "style", "template"):
            self.skip += 1
        for key, value in attrs:
            if key == "id":
                self.ids.add(value)
            if key in ("href", "src"):
                self.links.append(urlsplit(value))

    def handle_endtag(self, tag):
        if tag == "body":
            self.in_body = False
        if tag == "section":
            self.section = None
        if tag in ("script", "style", "template"):
            self.skip -= 1

    def handle_data(self, text):
        if self.in_body and not self.skip:
            self.text.append(text)
            if self.section:
                self.sections[self.section].append(text)


class PublicSite(unittest.TestCase):
    def test_preview(self):
        files = set(published_files())
        self.assertEqual(files, {"index.html", "site/asks-first.png", "site/today.png"})
        source = (DOCS / "index.html").read_text(encoding="utf-8")
        page = Page(source)
        self.assertTrue({"contact", "privacy", "terms", "free"} <= page.sections.keys())
        for section, disclosures in COST_DISCLOSURES.items():
            body = " ".join(" ".join(page.sections[section]).split())
            for disclosure in disclosures:
                self.assertIn(disclosure, body, f"Missing AI account or credits notice in {section}")
        self.assertIsNone(re.search(r"(?:privacy|support)\.html", source, re.I))
        contact = re.compile(r"mailto:|[\w.+%-]+@[\w.-]+\.[a-z]{2,}", re.I)
        if contact.search(unquote(html.unescape(source))) or contact.search("".join(page.text)):
            self.fail("Review public contact details")
        for link in page.links:
            if link.scheme == "data":
                self.assertTrue(link.path.startswith("image/svg+xml,"))
                continue
            if link.scheme == "https":
                self.assertEqual(link.netloc, "github.com")
                self.assertIn(link.path, {
                    "/fernandogarzaaa/HERON-Project/issues",
                    "/fernandogarzaaa/HERON-Project/releases",
                    "/fernandogarzaaa/HERON-Project/blob/main/docs/ACCEPTED_RISKS.md",
                })
                continue
            self.assertFalse(link.netloc or link.scheme)
            if link.path:
                self.assertIn(link.path, files)
            if link.fragment:
                self.assertIn(link.fragment, page.ids)

    def test_preview_keeps_the_iphone_upload_check_open(self):
        checklist = (DOCS / "app-review.md").read_text(encoding="utf-8")
        self.assertTrue(any(
            item.startswith("- [ ]") and "privacy and support pages" in item
            for item in checklist.splitlines()
        ), "The preview site does not replace the approved iPhone pages")

    def test_phone_destinations(self):
        page = Page((DOCS / "index.html").read_text(encoding="utf-8"))
        swift = ROOT / "ios/HeronPhone/Sources/HeronPhone/Views/Look.swift"
        links = dict(re.findall(r'static let (privacy|help) = URL\(string: "([^"]+)"\)',
                                swift.read_text(encoding="utf-8")))
        for name, section in {"privacy": "privacy", "help": "contact"}.items():
            self.assertEqual(links[name], f"https://fernandogarzaaa.github.io/HERON-Project/#{section}")
            self.assertIn(section, page.ids)


if __name__ == "__main__":
    unittest.main()
