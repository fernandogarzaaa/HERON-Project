#!/usr/bin/env python3
"""Unit tests for Stage 2a function-level test selection library (func_library.py)."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import func_library as fl


def write(root: Path, rel: str, text: str) -> None:
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text, encoding="utf-8")


def make_mini_repo(root: Path) -> None:
    write(root, "Cargo.toml", '[package]\nname = "mini"\nversion = "0.1.0"\n')
    write(root, "Cargo.lock", "# lock\n")
    write(root, "src/lib.rs", """
pub mod alpha;
pub mod beta;
pub mod invariants;
""")
    write(root, "src/alpha.rs", """
pub fn add(a: i32, b: i32) -> i32 {
    a + b
}

pub fn mul(a: i32, b: i32) -> i32 {
    a * b
}

pub fn raw_ptr(p: *const u8) -> u8 {
    unsafe { *p }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn test_add() {
        assert_eq!(add(1, 2), 3);
    }
    #[test]
    fn test_mul() {
        assert_eq!(mul(2, 3), 6);
    }
}
""")
    write(root, "src/beta.rs", """
use crate::alpha::add;

pub fn add_ten(x: i32) -> i32 {
    add(x, 10)
}

pub fn standalone(x: i32) -> i32 {
    x - 1
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn test_add_ten() {
        assert_eq!(add_ten(5), 15);
    }
    #[test]
    fn test_standalone() {
        assert_eq!(standalone(5), 4);
    }
}
""")
    write(root, "src/invariants/mod.rs", """
#[cfg(test)]
mod tests {
    #[test]
    fn always_runs() {
        assert!(true);
    }
}
""")
    write(root, "tests/security_invariants.rs", """
#[test]
fn sec_ok() {
    assert!(true);
}
""")
    write(root, "tests/alpha_int.rs", """
#[test]
fn int_calls_add() {
    assert_eq!(mini::alpha::add(2, 2), 4);
}
""")


class TestFuncLibrary(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name) / "repo"
        self.lib_dir = Path(self.tmp.name) / "lib"
        make_mini_repo(self.repo)
        self.lib = fl.FuncLibrary(self.lib_dir)
        self.lib.build_or_update(self.repo, incremental=False)
        self.lib.record_all_pass(self.repo, commit="base")

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_clean_tree_selects_nothing(self) -> None:
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertFalse(res["fallback_full_crate"])
        self.assertEqual(res["selected_lib_tests"], [])
        self.assertEqual(res["selected_integration_tests"], [])
        self.assertIn("security_invariants", res["always_run_integration_tests"])
        self.assertIn("invariants::", res["always_run_lib_prefixes"])

    def test_body_edit_narrows_to_reaching_tests(self) -> None:
        p = self.repo / "src/alpha.rs"
        p.write_text(p.read_text().replace("a * b", "a * b + 0"), encoding="utf-8")
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertFalse(res["fallback_full_crate"], res["fallback_reasons"])
        self.assertEqual(res["selected_lib_tests"], ["alpha::tests::test_mul"])
        self.assertEqual(res["selected_integration_tests"], [])

    def test_transitive_caller_selected(self) -> None:
        p = self.repo / "src/alpha.rs"
        p.write_text(p.read_text().replace("a + b", "a + b + 0"), encoding="utf-8")
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertFalse(res["fallback_full_crate"], res["fallback_reasons"])
        self.assertIn("alpha::tests::test_add", res["selected_lib_tests"])
        self.assertIn("beta::tests::test_add_ten", res["selected_lib_tests"])
        self.assertNotIn("beta::tests::test_standalone", res["selected_lib_tests"])
        self.assertIn("alpha_int", res["selected_integration_tests"])

    def test_fail_closed_on_unsafe_fn_edit(self) -> None:
        p = self.repo / "src/alpha.rs"
        p.write_text(p.read_text().replace("*p", "*p + 0"), encoding="utf-8")
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertTrue(res["fallback_full_crate"])
        self.assertTrue(len(res["fallback_reasons"]) > 0)

    def test_fail_closed_on_signature_change(self) -> None:
        p = self.repo / "src/alpha.rs"
        p.write_text(p.read_text().replace("pub fn mul(a: i32, b: i32)", "pub fn mul(a: i64, b: i64)"), encoding="utf-8")
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertTrue(res["fallback_full_crate"])
        self.assertTrue(any("sig_changed" in r or "non_test_skeleton_changed" in r for r in res["fallback_reasons"]))

    def test_fail_closed_on_cargo_toml_change(self) -> None:
        write(self.repo, "Cargo.toml", '[package]\nname = "mini"\nversion = "0.1.1"\n')
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertTrue(res["fallback_full_crate"])
        self.assertTrue(any("Cargo.toml" in r for r in res["fallback_reasons"]))

    def test_fail_closed_on_tampered_library(self) -> None:
        fp = self.lib_dir / "functions.json"
        fp.write_text(fp.read_text() + " ", encoding="utf-8")
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertTrue(res["fallback_full_crate"])
        self.assertTrue(any("library_integrity" in r for r in res["fallback_reasons"]))

    def test_coverage_refines_static_graph(self) -> None:
        self.lib.build_or_update(
            self.repo,
            coverage_targets={
                "libmod:alpha": {"src/alpha.rs": [2, 3]},
                "libmod:beta": {"src/beta.rs": [8, 9]},
                "integration:alpha_int": {},
            },
            incremental=True,
        )
        p = self.repo / "src/alpha.rs"
        p.write_text(p.read_text().replace("a + b", "a + b + 0"), encoding="utf-8")
        res = fl.select_affected_tests(self.repo, self.lib_dir)
        self.assertFalse(res["fallback_full_crate"])
        self.assertTrue(res["coverage_grounded"])
        self.assertEqual(res["selected_lib_tests"], ["alpha::tests::test_add"])
        self.assertEqual(res["selected_integration_tests"], [])


if __name__ == "__main__":
    unittest.main()
