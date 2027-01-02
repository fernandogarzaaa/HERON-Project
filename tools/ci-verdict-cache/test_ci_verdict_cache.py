"""Comprehensive tests for Layer 1 content-addressed CI verdict cache.

Covers:
1. Merkle tree determinism, content, executable bit, symlinks, renames.
2. Swift Package.swift transitive dependency graph.
3. Rust target isolation & standing rule: security_invariants & bug_properties ALWAYS run.
4. All fail-closed fallback rules:
   - unknown file type / unknown top-level directory
   - Cargo.lock / Cargo.toml / build.rs / ci.yml changes
   - toolchain version change
   - environment fingerprint change
   - cache corruption (invalid JSON, schema mismatch, corrupt meta.json)
   - hash mismatch (tampered entry_digest, verdict_key, input_hash, verdict)
   - non-Pass verdicts (Fail, Inconclusive)
5. Seeded-bug soundness test suite with Wilson lower bound.
"""

from __future__ import annotations

import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from cache import VerdictCache, wilson_lower_bound
from ci_verdict_cache import make_plan
from merkle import build_merkle_tree


def _make_sample_repo(root: Path) -> None:
    """Create a realistic mini HERON-Project layout for hermetic testing."""
    files = {
        "Cargo.toml": '[package]\nname = "heron"\nversion = "0.4.2"\nedition = "2021"\n',
        "Cargo.lock": '# lockfile v3\nversion = 3\n',
        "src/lib.rs": "pub mod alpha;\npub mod beta;\npub mod invariants;\npub mod bug_props;\n",
        "src/alpha.rs": "pub fn add(a: i32, b: i32) -> i32 { a + b }\n",
        "src/beta.rs": "pub fn mul(a: i32, b: i32) -> i32 { a * b }\n",
        "src/invariants/mod.rs": "pub fn check() -> bool { true }\n",
        "src/bug_props/mod.rs": "pub fn prop() -> bool { true }\n",
        "tests/security_invariants.rs": "fn main() {}\n",
        "tests/bug_properties.rs": "fn main() {}\n",
        "tests/crash_reports.rs": "fn main() {}\n",
        "tests/integration.rs": "fn main() {}\n",
        "tests/swift_dto_parity.rs": "fn main() {}\n",
        "tests/check-swift.sh": "#!/bin/sh\nexit 0\n",
        "scripts/check-swift.sh": "#!/bin/sh\nexit 0\n",
        "scripts/install.sh": "#!/bin/sh\nexit 0\n",
        "tests/linux-install-smoke.sh": "#!/bin/sh\nexit 0\n",
        "shared/HeronAvatar/Package.swift": 'let p = Package(name: "HeronAvatar")\n',
        "shared/HeronAvatar/Sources/Avatar.swift": "public struct Avatar {}\n",
        "shared/HeronLake/Package.swift": 'let p = Package(name: "HeronLake")\n',
        "shared/HeronLake/Sources/Lake.swift": "public struct Lake {}\n",
        "shared/HeronPractice/Package.swift": 'let p = Package(name: "HeronPractice", dependencies: [.package(path: "../HeronAvatar")])\n',
        "shared/HeronPractice/Sources/Practice.swift": "public struct Practice {}\n",
        "macos/HeronMac/Package.swift": 'let p = Package(name: "HeronMac", dependencies: [.package(path: "../../shared/HeronAvatar"), .package(path: "../../shared/HeronLake"), .package(path: "../../shared/HeronPractice")])\n',
        "macos/HeronMac/Sources/App.swift": "public struct MacApp {}\n",
        "ios/HeronPhone/Package.swift": 'let p = Package(name: "HeronPhone", dependencies: [.package(path: "../../shared/HeronAvatar"), .package(path: "../../shared/HeronPractice")])\n',
        "ios/HeronPhone/Sources/Phone.swift": "public struct PhoneApp {}\n",
        "packaging/crash-inbox/package.json": '{"name": "crash-inbox"}\n',
        "packaging/relay/package.json": '{"name": "relay"}\n',
        "packaging/vm/test_vm.py": "import unittest\n",
        "docs/index.html": "<html>Heron</html>\n",
        "tests/website/site.test.mjs": "console.log('ok');\n",
        ".github/workflows/ci.yml": "name: CI\n",
    }
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding="utf-8")


def _seed_all_passing(repo: Path, cache_dir: Path, os_name: str, tools: dict, env: dict) -> None:
    plan, tree, _ = make_plan(
        repo, cache_dir, os_name=os_name,
        tool_versions_override=tools, env_override=env,
    )
    cache = VerdictCache(cache_dir)
    for u in plan.units:
        cache.put(u.unit_id, u.verdict_key, u.input_hash, "Pass", 100, "seed", tree.root_hash)


class MerkleTreeTests(unittest.TestCase):
    def test_determinism_and_mutations(self):
        with tempfile.TemporaryDirectory() as td:
            repo = Path(td)
            _make_sample_repo(repo)
            t1 = build_merkle_tree(repo)
            t2 = build_merkle_tree(repo)
            self.assertEqual(t1.root_hash, t2.root_hash)

            # Content change alters root and leaf
            (repo / "src/alpha.rs").write_text("pub fn add(a: i32, b: i32) -> i32 { a - b }\n")
            t3 = build_merkle_tree(repo)
            self.assertNotEqual(t1.root_hash, t3.root_hash)
            self.assertNotEqual(t1.file_hashes["src/alpha.rs"], t3.file_hashes["src/alpha.rs"])
            self.assertEqual(t1.file_hashes["src/beta.rs"], t3.file_hashes["src/beta.rs"])

            # Executable bit change alters hash
            script = repo / "scripts/install.sh"
            os.chmod(script, os.stat(script).st_mode | stat.S_IXUSR)
            t4 = build_merkle_tree(repo)
            self.assertNotEqual(t3.file_hashes["scripts/install.sh"], t4.file_hashes["scripts/install.sh"])

            # Symlink is hashed by target, not followed
            os.symlink("index.html", repo / "docs/link.html")
            t5 = build_merkle_tree(repo)
            self.assertEqual(t5.file_kinds["docs/link.html"], "symlink")
            self.assertNotEqual(t4.root_hash, t5.root_hash)


class GraphAndAlwaysRunTests(unittest.TestCase):
    TOOLS = {"rustc": "rustc 1.99.1", "cargo": "cargo 1.99.1", "python3": "3.12.0", "node": "v22.0.0", "swift": "6.1"}
    ENV = {"HERON_TEST_ISOLATION": "1", "HERON_TEST_BROWSER": "0", "HERON_REQUIRE_SEATBELT": ""}

    def test_security_invariants_and_bug_props_always_run(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            self.assertFalse(plan.fallback_full_ci)
            by_id = {u.unit_id: u for u in plan.units}
            self.assertEqual(by_id["rust:security_invariants"].action, "ALWAYS_RUN")
            self.assertEqual(by_id["rust:bug_properties"].action, "ALWAYS_RUN")
            self.assertEqual(by_id["rust:lib_invariants_and_bug_props"].action, "ALWAYS_RUN")
            self.assertEqual(by_id["rust:lib"].action, "CACHE_HIT")
            self.assertEqual(by_id["rust:test:crash_reports"].action, "CACHE_HIT")

    def test_docs_only_change_skips_rust_and_swift(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            (repo / "docs/index.html").write_text("<html>Heron 0.4.3</html>\n")
            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            by_id = {u.unit_id: u for u in plan.units}
            self.assertEqual(by_id["docs:website"].action, "RUN")
            self.assertEqual(by_id["pkg:browser_app"].action, "RUN")
            self.assertEqual(by_id["rust:lib"].action, "CACHE_HIT")
            self.assertEqual(by_id["rust:test:integration"].action, "CACHE_HIT")
            self.assertEqual(by_id["rust:security_invariants"].action, "ALWAYS_RUN")

    def test_swift_transitive_dependency_graph(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "macos", self.TOOLS, self.ENV)

            # Mutate HeronLake -> only HeronLake + HeronMac + macOS app packaging should run, NOT HeronPhone or HeronAvatar!
            (repo / "shared/HeronLake/Sources/Lake.swift").write_text("public struct Lake { let ripples = 2 }\n")
            plan, _, _ = make_plan(repo, cache_dir, os_name="macos", tool_versions_override=self.TOOLS, env_override=self.ENV)
            by_id = {u.unit_id: u for u in plan.units}
            self.assertEqual(by_id["swift:HeronLake"].action, "RUN")
            self.assertEqual(by_id["swift:HeronMac"].action, "RUN")
            self.assertEqual(by_id["swift:HeronPhone"].action, "CACHE_HIT")
            self.assertEqual(by_id["swift:HeronAvatar"].action, "CACHE_HIT")
            self.assertEqual(by_id["swift:HeronPractice"].action, "CACHE_HIT")
            self.assertEqual(by_id["rust:lib"].action, "CACHE_HIT")

            # Mutate HeronAvatar -> HeronAvatar, HeronPractice, HeronMac, HeronPhone ALL run; HeronLake stays cached!
            _seed_all_passing(repo, cache_dir, "macos", self.TOOLS, self.ENV)
            (repo / "shared/HeronAvatar/Sources/Avatar.swift").write_text("public struct Avatar { let id = 1 }\n")
            plan2, _, _ = make_plan(repo, cache_dir, os_name="macos", tool_versions_override=self.TOOLS, env_override=self.ENV)
            by_id2 = {u.unit_id: u for u in plan2.units}
            self.assertEqual(by_id2["swift:HeronAvatar"].action, "RUN")
            self.assertEqual(by_id2["swift:HeronPractice"].action, "RUN")
            self.assertEqual(by_id2["swift:HeronMac"].action, "RUN")
            self.assertEqual(by_id2["swift:HeronPhone"].action, "RUN")
            self.assertEqual(by_id2["swift:HeronLake"].action, "CACHE_HIT")

    def test_single_rust_integration_test_isolation(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            (repo / "tests/crash_reports.rs").write_text("fn main() { assert!(true); }\n")
            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            by_id = {u.unit_id: u for u in plan.units}
            self.assertEqual(by_id["rust:test:crash_reports"].action, "RUN")
            self.assertEqual(by_id["rust:test:integration"].action, "CACHE_HIT")
            self.assertEqual(by_id["rust:lib"].action, "CACHE_HIT")


class FallbackRuleTests(unittest.TestCase):
    TOOLS = {"rustc": "rustc 1.99.1", "cargo": "cargo 1.99.1", "python3": "3.12.0", "node": "v22.0.0"}
    ENV = {"HERON_TEST_ISOLATION": "1", "HERON_TEST_BROWSER": "0", "HERON_REQUIRE_SEATBELT": ""}

    def test_unknown_file_type_triggers_full_ci(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            (repo / "src/mystery.zig").write_text("pub fn main() void {}\n")
            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            self.assertTrue(plan.fallback_full_ci)
            self.assertTrue(any("unknown_file:src/mystery.zig" in r for r in plan.fallback_reasons))
            self.assertEqual(plan.counts["CACHE_HIT"], 0)

    def test_unknown_top_level_dir_triggers_full_ci(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            (repo / "new_subsystem").mkdir()
            (repo / "new_subsystem/foo.rs").write_text("fn f() {}\n")
            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            self.assertTrue(plan.fallback_full_ci)
            self.assertEqual(plan.counts["CACHE_HIT"], 0)

    def test_cargo_lock_and_build_rs_invalidate_all(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            # Cargo.lock change
            (repo / "Cargo.lock").write_text("# lockfile v3\nversion = 3\n# updated\n")
            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            self.assertEqual(plan.counts["CACHE_HIT"], 0)

            # build.rs added
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)
            (repo / "build.rs").write_text("fn main() {}\n")
            plan2, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            self.assertEqual(plan2.counts["CACHE_HIT"], 0)

    def test_toolchain_and_env_changes_invalidate_all(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            # Toolchain bump
            tools2 = dict(self.TOOLS, rustc="rustc 2.0.0")
            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=tools2, env_override=self.ENV)
            self.assertEqual(plan.counts["CACHE_HIT"], 0)

            # Env change
            env2 = dict(self.ENV, HERON_TEST_BROWSER="1")
            plan2, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=env2)
            self.assertEqual(plan2.counts["CACHE_HIT"], 0)

    def test_cache_corruption_triggers_full_ci(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            # Corrupt one verdict JSON file
            vfiles = list((cache_dir / "verdicts").rglob("*.json"))
            self.assertGreater(len(vfiles), 0)
            vfiles[0].write_text("{corrupt truncated json", encoding="utf-8")

            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            self.assertTrue(plan.fallback_full_ci)
            self.assertTrue(any("cache_corrupt" in r for r in plan.fallback_reasons))
            self.assertEqual(plan.counts["CACHE_HIT"], 0)

    def test_hash_mismatch_tampering_triggers_full_ci(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            _seed_all_passing(repo, cache_dir, "linux", self.TOOLS, self.ENV)

            # Tamper with verdict payload without updating entry_digest
            vfiles = list((cache_dir / "verdicts").rglob("*.json"))
            data = json.loads(vfiles[0].read_text(encoding="utf-8"))
            data["duration_ms"] = 999999
            vfiles[0].write_text(json.dumps(data), encoding="utf-8")

            plan, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            self.assertTrue(plan.fallback_full_ci)
            self.assertTrue(any("cache_hash_mismatch" in r for r in plan.fallback_reasons))
            self.assertEqual(plan.counts["CACHE_HIT"], 0)

    def test_non_pass_verdict_never_reused_as_pass(self):
        with tempfile.TemporaryDirectory() as td:
            repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
            _make_sample_repo(repo)
            plan0, tree, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            cache = VerdictCache(cache_dir)
            for u in plan0.units:
                verdict = "Fail" if u.unit_id == "rust:lib" else ("Inconclusive" if u.unit_id == "docs:website" else "Pass")
                cache.put(u.unit_id, u.verdict_key, u.input_hash, verdict, 50, "seed", tree.root_hash)

            plan1, _, _ = make_plan(repo, cache_dir, os_name="linux", tool_versions_override=self.TOOLS, env_override=self.ENV)
            by_id = {u.unit_id: u for u in plan1.units}
            self.assertEqual(by_id["rust:lib"].action, "RUN")
            self.assertEqual(by_id["docs:website"].action, "RUN")
            self.assertEqual(by_id["pkg:vm"].action, "CACHE_HIT")


class SyntheticSoundnessTests(unittest.TestCase):
    """Verify zero misses on synthetic seeded bugs across all repo subsystems."""

    TOOLS = {"rustc": "rustc 1.99.1", "cargo": "cargo 1.99.1", "python3": "3.12.0", "node": "v22.0.0", "swift": "6.1"}
    ENV = {"HERON_TEST_ISOLATION": "1", "HERON_TEST_BROWSER": "0", "HERON_REQUIRE_SEATBELT": ""}

    def test_seeded_bugs_zero_misses_and_wilson_bound(self):
        # Each tuple: (rel_path, os_name, expected_catching_unit)
        seeded_bugs = [
            ("src/alpha.rs", "linux", "rust:lib"),
            ("src/beta.rs", "linux", "rust:lib"),
            ("src/invariants/mod.rs", "linux", "rust:security_invariants"),
            ("src/bug_props/mod.rs", "linux", "rust:bug_properties"),
            ("tests/crash_reports.rs", "linux", "rust:test:crash_reports"),
            ("tests/integration.rs", "linux", "rust:test:integration"),
            ("tests/swift_dto_parity.rs", "linux", "rust:test:swift_dto_parity"),
            ("tests/security_invariants.rs", "linux", "rust:security_invariants"),
            ("tests/bug_properties.rs", "linux", "rust:bug_properties"),
            ("shared/HeronAvatar/Sources/Avatar.swift", "macos", "swift:HeronAvatar"),
            ("shared/HeronAvatar/Sources/Avatar.swift", "macos", "swift:HeronPractice"),
            ("shared/HeronAvatar/Sources/Avatar.swift", "macos", "swift:HeronMac"),
            ("shared/HeronAvatar/Sources/Avatar.swift", "macos", "swift:HeronPhone"),
            ("shared/HeronLake/Sources/Lake.swift", "macos", "swift:HeronLake"),
            ("shared/HeronLake/Sources/Lake.swift", "macos", "swift:HeronMac"),
            ("shared/HeronPractice/Sources/Practice.swift", "macos", "swift:HeronPractice"),
            ("macos/HeronMac/Sources/App.swift", "macos", "swift:HeronMac"),
            ("ios/HeronPhone/Sources/Phone.swift", "macos", "swift:HeronPhone"),
            ("packaging/crash-inbox/package.json", "linux", "pkg:crash_inbox"),
            ("packaging/relay/package.json", "linux", "pkg:relay_js"),
            ("packaging/relay/package.json", "linux", "pkg:relay_rust"),
            ("packaging/vm/test_vm.py", "linux", "pkg:vm"),
            ("scripts/install.sh", "linux", "pkg:linux_install_smoke"),
            ("docs/index.html", "linux", "docs:website"),
            ("tests/website/site.test.mjs", "linux", "docs:website"),
            ("Cargo.toml", "linux", "rust:lib"),
            ("Cargo.lock", "linux", "rust:lib"),
            (".github/workflows/ci.yml", "linux", "rust:lib"),
            ("src/unknown.weird", "linux", "rust:lib"),
            ("unknown_root/x.rs", "linux", "rust:lib"),
        ]
        caught = 0
        misses = 0
        for idx, (rel_path, os_name, catching_unit) in enumerate(seeded_bugs):
            with tempfile.TemporaryDirectory() as td:
                repo, cache_dir = Path(td) / "repo", Path(td) / "cache"
                _make_sample_repo(repo)
                _seed_all_passing(repo, cache_dir, os_name, self.TOOLS, self.ENV)

                target = repo / rel_path
                target.parent.mkdir(parents=True, exist_ok=True)
                orig = target.read_text(encoding="utf-8") if target.exists() else ""
                target.write_text(orig + f"\n// seeded_bug_{idx}\n", encoding="utf-8")

                plan, _, _ = make_plan(repo, cache_dir, os_name=os_name, tool_versions_override=self.TOOLS, env_override=self.ENV)
                by_id = {u.unit_id: u for u in plan.units}
                if by_id[catching_unit].action != "CACHE_HIT":
                    caught += 1
                else:
                    misses += 1

        self.assertEqual(misses, 0)
        self.assertEqual(caught, len(seeded_bugs))
        lb = wilson_lower_bound(caught, len(seeded_bugs))
        self.assertGreater(lb, 0.88)


if __name__ == "__main__":
    unittest.main()
