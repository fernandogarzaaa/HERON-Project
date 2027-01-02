"""Dependency graph & CI test-unit mapping for HERON-Project.

Derives:
- Rust targets from `cargo metadata --no-deps --format-version 1` (with fallback
  to Cargo.toml / tests/*.rs scanning if cargo is unavailable).
- Swift package dependency graph directly from `Package.swift` files.
- Packaging, smoke, browser, relay, eval, and docs suites matching `.github/workflows/ci.yml`.
- Always-run security invariants and bug properties (never cached away).
- Fail-closed fallback on unknown files, build-script/Cargo.lock/workflow/tool changes.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Set, Tuple

from merkle import MerkleTree

# Files whose modification forces a fail-closed FULL CI run.
GLOBAL_INVALIDATION_PATHS: Set[str] = {
    "Cargo.toml",
    "Cargo.lock",
    "build.rs",
    "rust-toolchain",
    "rust-toolchain.toml",
    ".github/workflows/ci.yml",
}

GLOBAL_INVALIDATION_PREFIXES: Tuple[str, ...] = (
    ".cargo/",
    "tools/ci-verdict-cache/",
)

# Known safe file extensions that the graph understands.
# Any file with an unknown extension outside recognized asset/doc trees triggers full CI.
KNOWN_EXTENSIONS: Set[str] = {
    ".rs", ".toml", ".lock", ".swift", ".h", ".m", ".mm", ".c", ".cpp", ".hpp",
    ".metal", ".storyboard", ".xib", ".xcassets", ".xcstrings", ".plist",
    ".entitlements", ".pbxproj", ".xcworkspacedata", ".xcscheme", ".xcconfig",
    ".py", ".sh", ".ps1", ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".json",
    ".yaml", ".yml", ".md", ".txt", ".html", ".css", ".svg", ".png", ".jpg",
    ".jpeg", ".webp", ".gif", ".ico", ".icns", ".usdz", ".usda", ".usdc", ".glb",
    ".gltf", ".wav", ".mp3", ".m4a", ".ogg", ".onnx", ".bin", ".csv", ".sql",
    ".xml", ".cfg", ".ini", ".gitignore", ".gitattributes", ".editorconfig",
    ".resolved", ".sample", ".example", ".tmpl", ".j2", ".pdf", ".woff", ".woff2",
    ".ttf", ".otf", ".icns", ".car", ".strings", ".stringsdict", ".modulemap",
    ".priv", ".pub", ".pem", ".crt", ".service", ".socket", ".desktop", ".dockerfile",
    ".tsv", ".jsonl", ".log", ".tmp", ".env", ".xcprivacy", ".jsonc", ".gz", ".mil",
    ".sha256", ".iss", ".hdr", ".ods", ".xls", ".xlsx", ".docx", ".odt", ".pptx",
}

KNOWN_BASENAMES: Set[str] = {
    "LICENSE", "LICENSE-MIT", "LICENSE-APACHE", "NOTICE", "Makefile", "Dockerfile",
    "Procfile", "CNAME", "AUTHORS", "CHANGELOG", "README", "VERSION", ".gitignore",
    ".gitattributes", ".dockerignore", ".npmignore", ".prettierignore", ".eslintrc",
    "rust-toolchain", "Contents.json", ".env",
}

# Recognized top-level directories/files in HERON-Project.
KNOWN_TOP_LEVEL_ROOTS: Set[str] = {
    "src", "tests", "shared", "macos", "ios", "packaging", "scripts", "eval",
    "bench", "docs", "tools", ".github", ".cargo", "assets", "examples", "benches",
    "Cargo.toml", "Cargo.lock", "build.rs", "README.md", "CHANGELOG.md",
    "LICENSE", "LICENSE-MIT", "LICENSE-APACHE", "NOTICE", "SECURITY.md",
    "CONTRIBUTING.md", "AGENTS.md", "CLAUDE.md", ".gitignore", ".gitattributes",
    "rust-toolchain", "rust-toolchain.toml", "heron.toml",
    ".audit", ".claude", ".impeccable", ".skein", "THIRD_PARTY_NOTICES.md", "qualification",
}

# Always-run units: NEVER cached away per standing rule.
ALWAYS_RUN_UNITS: Set[str] = {
    "rust:security_invariants",
    "rust:bug_properties",
    "rust:lib_invariants_and_bug_props",
}


@dataclass(frozen=True)
class TestUnit:
    unit_id: str
    category: str  # "rust" | "swift" | "packaging" | "eval" | "docs"
    os_set: Tuple[str, ...]  # ("linux", "macos", "windows")
    command: Tuple[str, ...]
    input_paths: Tuple[str, ...]
    always_run: bool = False
    working_dir: Optional[str] = None
    description: str = ""


@dataclass
class RepoGraph:
    units: Dict[str, TestUnit]
    swift_deps: Dict[str, List[str]]
    unknown_files: List[str] = field(default_factory=list)
    global_invalidation_files: List[str] = field(default_factory=list)
    rust_metadata_source: str = "cargo_metadata"


def _discover_rust_integration_tests(repo_root: Path, tree: MerkleTree) -> Tuple[List[str], str]:
    """Use cargo metadata --no-deps to discover Rust integration test targets."""
    try:
        proc = subprocess.run(
            ["cargo", "metadata", "--no-deps", "--format-version", "1"],
            cwd=str(repo_root),
            capture_output=True,
            text=True,
            timeout=30,
        )
        if proc.returncode == 0:
            meta = json.loads(proc.stdout)
            names: List[str] = []
            for pkg in meta.get("packages", []):
                for tgt in pkg.get("targets", []):
                    if "test" in tgt.get("kind", []):
                        names.append(tgt["name"])
            if names:
                return (sorted(set(names)), "cargo_metadata")
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError):
        pass

    # Fallback: scan tests/*.rs from Merkle tree
    names = []
    for p in tree.files_under("tests"):
        parts = p.split("/")
        if len(parts) == 2 and parts[1].endswith(".rs"):
            names.append(parts[1][:-3])
    return (sorted(set(names)), "filesystem_scan")


def parse_swift_package_graph(repo_root: Path, tree: MerkleTree) -> Dict[str, List[str]]:
    """Parse Package.swift files to build package_dir -> [direct_local_dep_dirs]."""
    pkg_files = [p for p in tree.file_hashes if p.endswith("/Package.swift") or p == "Package.swift"]
    direct_deps: Dict[str, List[str]] = {}
    path_re = re.compile(r'\.package\s*\(\s*path\s*:\s*"([^"]+)"\s*\)')

    for pkg_rel in sorted(pkg_files):
        pkg_dir = os.path.dirname(pkg_rel)
        abs_pkg = repo_root / pkg_rel
        deps: List[str] = []
        try:
            text = abs_pkg.read_text(encoding="utf-8", errors="replace")
            for match in path_re.finditer(text):
                raw_dep = match.group(1)
                resolved = os.path.normpath(os.path.join(pkg_dir, raw_dep)).replace(os.sep, "/")
                deps.append(resolved)
        except OSError:
            pass
        direct_deps[pkg_dir] = sorted(set(deps))

    # Compute transitive closure
    transitive: Dict[str, List[str]] = {}
    for pkg in direct_deps:
        seen: Set[str] = set()
        stack = list(direct_deps[pkg])
        while stack:
            cur = stack.pop()
            if cur in seen:
                continue
            seen.add(cur)
            for nxt in direct_deps.get(cur, []):
                if nxt not in seen:
                    stack.append(nxt)
        transitive[pkg] = sorted(seen)
    return transitive


def detect_unknown_files(tree: MerkleTree) -> List[str]:
    """Identify any files with unknown roots or unknown extensions (fail-closed)."""
    unknown: List[str] = []
    for p in sorted(tree.file_hashes.keys()):
        top = p.split("/", 1)[0]
        if top not in KNOWN_TOP_LEVEL_ROOTS:
            unknown.append(p)
            continue
        base = os.path.basename(p)
        if base in KNOWN_BASENAMES:
            continue
        _, ext = os.path.splitext(base)
        if not ext:
            # Allow extensionless scripts under scripts/ or tests/ or .github/
            if top in {"scripts", "tests", ".github", "packaging", "docs"}:
                continue
            unknown.append(p)
            continue
        if ext.lower() not in KNOWN_EXTENSIONS:
            unknown.append(p)
    return unknown


def is_global_invalidation_path(rel_path: str) -> bool:
    if rel_path in GLOBAL_INVALIDATION_PATHS:
        return True
    for pref in GLOBAL_INVALIDATION_PREFIXES:
        if rel_path.startswith(pref):
            return True
    return False


_INCLUDE_RE = re.compile(r'include_(?:str|bytes)!\(\s*"([^"]+)"')


def embedded_inputs(repo_root: Path, tree: MerkleTree) -> List[str]:
    """Files outside src/ that Rust sources or tests pull in with include_str!/include_bytes!.

    A change to one of them changes the compiled test binary, so every Rust unit
    must treat it as an input. Missing this made a scripts/install.sh edit skip
    tests/release_versions.rs.
    """
    found: Set[str] = set()
    root = Path(repo_root).resolve()
    for rel in list(tree.files_under("src")) + list(tree.files_under("tests")):
        if not rel.endswith(".rs"):
            continue
        try:
            text = (root / rel).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for m in _INCLUDE_RE.finditer(text):
            target = (root / rel).parent / m.group(1)
            try:
                trel = target.resolve().relative_to(root).as_posix()
            except (OSError, ValueError):
                continue
            if trel in tree.file_hashes:
                found.add(trel)
    return sorted(found)


def build_repo_graph(repo_root: Path, tree: MerkleTree) -> RepoGraph:
    """Construct the complete CI dependency graph for HERON-Project."""
    units: Dict[str, TestUnit] = {}
    rust_tests, meta_source = _discover_rust_integration_tests(repo_root, tree)
    swift_deps = parse_swift_package_graph(repo_root, tree)

    src_files = tree.files_under("src")
    fixture_files = tree.files_under("tests/fixtures")
    cargo_manifests = [p for p in ("Cargo.toml", "Cargo.lock", "build.rs") if p in tree.file_hashes]
    rust_core_inputs = sorted(set(cargo_manifests + src_files + fixture_files + embedded_inputs(repo_root, tree)))

    # --- ALWAYS-RUN SECURITY INVARIANTS & BUG PROPERTIES (never cached away) ---
    units["rust:security_invariants"] = TestUnit(
        unit_id="rust:security_invariants",
        category="rust",
        os_set=("linux", "macos", "windows"),
        command=("cargo", "test", "--locked", "--test", "security_invariants"),
        input_paths=tuple(sorted(set(rust_core_inputs + [p for p in ("tests/security_invariants.rs",) if p in tree.file_hashes]))),
        always_run=True,
        description="Security invariants (always run, never cached away)",
    )
    units["rust:bug_properties"] = TestUnit(
        unit_id="rust:bug_properties",
        category="rust",
        os_set=("linux", "macos", "windows"),
        command=("cargo", "test", "--locked", "--test", "bug_properties"),
        input_paths=tuple(sorted(set(rust_core_inputs + [p for p in ("tests/bug_properties.rs",) if p in tree.file_hashes]))),
        always_run=True,
        description="Bug property tests (always run, never cached away)",
    )
    units["rust:lib_invariants_and_bug_props"] = TestUnit(
        unit_id="rust:lib_invariants_and_bug_props",
        category="rust",
        os_set=("linux", "macos", "windows"),
        command=("cargo", "test", "--locked", "--lib", "invariants"),
        input_paths=tuple(rust_core_inputs),
        always_run=True,
        description="Library invariant unit tests (always run, never cached away)",
    )

    # --- RUST LIB UNIT TESTS ---
    units["rust:lib"] = TestUnit(
        unit_id="rust:lib",
        category="rust",
        os_set=("linux", "macos", "windows"),
        command=("cargo", "test", "--locked", "--lib"),
        input_paths=tuple(rust_core_inputs),
        description="Rust library unit tests",
    )

    # --- RUST INTEGRATION TESTS (one verdict unit per tests/<name>.rs) ---
    for tname in rust_tests:
        if tname in {"security_invariants", "bug_properties"}:
            continue
        tfile = f"tests/{tname}.rs"
        extra: List[str] = [tfile] if tfile in tree.file_hashes else []
        if tname == "swift_dto_parity":
            extra.extend(tree.files_under("macos/HeronMac"))
            extra.extend(tree.files_under("ios/HeronPhone"))
        elif tname == "eval_replay":
            extra.extend(tree.files_under("eval"))
        elif tname == "release_versions":
            extra.extend(tree.files_under("packaging"))
            extra.extend(tree.files_under("macos"))
            extra.extend(tree.files_under("ios"))
        units[f"rust:test:{tname}"] = TestUnit(
            unit_id=f"rust:test:{tname}",
            category="rust",
            os_set=("linux", "macos", "windows"),
            command=("cargo", "test", "--locked", "--test", tname),
            input_paths=tuple(sorted(set(rust_core_inputs + extra))),
            description=f"Rust integration test tests/{tname}.rs",
        )

    # --- RUST CLIPPY (macOS PRs in ci.yml) ---
    all_rs_tests = [p for p in tree.files_under("tests") if p.endswith(".rs")]
    units["rust:clippy"] = TestUnit(
        unit_id="rust:clippy",
        category="rust",
        os_set=("macos",),
        command=("cargo", "clippy", "--locked", "--all-targets", "--", "-D", "warnings"),
        input_paths=tuple(sorted(set(rust_core_inputs + all_rs_tests))),
        description="Rust clippy --all-targets -D warnings",
    )

    # --- SWIFT PACKAGES (graph derived from Package.swift) ---
    swift_scripts = [p for p in ("tests/check-swift.sh", "scripts/check-swift.sh") if p in tree.file_hashes]
    for pkg_dir, deps in sorted(swift_deps.items()):
        pkg_name = os.path.basename(pkg_dir)
        pkg_inputs: List[str] = list(swift_scripts)
        pkg_inputs.extend(tree.files_under(pkg_dir))
        for d in deps:
            pkg_inputs.extend(tree.files_under(d))
        if pkg_dir == "ios/HeronPhone":
            pkg_inputs.extend(tree.files_under("ios/Heron"))
        units[f"swift:{pkg_name}"] = TestUnit(
            unit_id=f"swift:{pkg_name}",
            category="swift",
            os_set=("macos",),
            command=("swift", "test", "--package-path", pkg_dir),
            input_paths=tuple(sorted(set(pkg_inputs))),
            description=f"Swift package {pkg_dir} (deps: {', '.join(deps) or 'none'})",
        )

    # --- PACKAGING, SMOKE, BROWSER, RELAY, EVAL, DOCS ---
    units["pkg:ios_review"] = TestUnit(
        unit_id="pkg:ios_review",
        category="packaging",
        os_set=("linux",),
        command=("bash", "-c", "python3 packaging/ios/review_check.py && python3 -m unittest discover -s packaging/ios"),
        input_paths=tuple(sorted(set(tree.files_under("packaging/ios") + tree.files_under("ios")))),
        description="iOS App Store review checks",
    )
    units["pkg:linux_install_smoke"] = TestUnit(
        unit_id="pkg:linux_install_smoke",
        category="packaging",
        os_set=("linux",),
        command=("bash", "tests/linux-install-smoke.sh"),
        input_paths=tuple(sorted(p for p in ("tests/linux-install-smoke.sh", "scripts/install.sh") if p in tree.file_hashes)),
        description="Linux installer smoke test",
    )
    units["pkg:server_setup_smoke"] = TestUnit(
        unit_id="pkg:server_setup_smoke",
        category="packaging",
        os_set=("linux",),
        command=("bash", "tests/server-setup-smoke.sh"),
        input_paths=tuple(sorted(set(tree.files_under("packaging/server") + [p for p in ("tests/server-setup-smoke.sh",) if p in tree.file_hashes]))),
        description="Server setup smoke test",
    )
    units["pkg:meeting_server_smoke"] = TestUnit(
        unit_id="pkg:meeting_server_smoke",
        category="packaging",
        os_set=("linux",),
        command=("bash", "tests/meeting-server-smoke.sh"),
        input_paths=tuple(sorted(set(tree.files_under("packaging/meeting") + [p for p in ("tests/meeting-server-smoke.sh",) if p in tree.file_hashes]))),
        description="Meeting server smoke test",
    )
    units["pkg:windows_install_smoke"] = TestUnit(
        unit_id="pkg:windows_install_smoke",
        category="packaging",
        os_set=("linux",),
        command=("pwsh", "-NoProfile", "-File", "tests/windows-install-smoke.ps1"),
        input_paths=tuple(sorted(p for p in ("tests/windows-install-smoke.ps1", "scripts/install.ps1") if p in tree.file_hashes)),
        description="Windows download installer smoke test",
    )
    units["pkg:mac_install_and_identity"] = TestUnit(
        unit_id="pkg:mac_install_and_identity",
        category="packaging",
        os_set=("linux",),
        command=("bash", "-c", "bash tests/mac-install-smoke.sh && bash tests/release-feed-smoke.sh && bash packaging/macos/check-identity-models.sh && python3 -m unittest discover -s packaging/macos/identity"),
        input_paths=tuple(sorted(set(
            tree.files_under("packaging/macos")
            + [p for p in ("tests/mac-install-smoke.sh", "tests/release-feed-smoke.sh", "scripts/install.sh") if p in tree.file_hashes]
        ))),
        description="Mac installer, release feed, and identity model tests",
    )
    units["pkg:vm"] = TestUnit(
        unit_id="pkg:vm",
        category="packaging",
        os_set=("linux",),
        command=("python3", "-m", "unittest", "discover", "-s", "packaging/vm"),
        input_paths=tuple(sorted(tree.files_under("packaging/vm"))),
        description="VM guest agent unit tests",
    )
    units["pkg:linux_server_smoke"] = TestUnit(
        unit_id="pkg:linux_server_smoke",
        category="packaging",
        os_set=("linux",),
        command=("bash", "-c", "cargo build --locked --bin heron && sudo bash tests/linux-server-smoke.sh target/debug/heron"),
        input_paths=tuple(sorted(set(rust_core_inputs + tree.files_under("packaging/server") + [p for p in ("tests/linux-server-smoke.sh",) if p in tree.file_hashes]))),
        description="Linux systemd server smoke test",
    )
    units["pkg:browser_app"] = TestUnit(
        unit_id="pkg:browser_app",
        category="packaging",
        os_set=("linux",),
        command=("node", "--test", "tests/browser_app.test.cjs"),
        input_paths=tuple(sorted(set(
            tree.files_under("src/server")
            + tree.files_under("docs")
            + [p for p in ("tests/browser_app.test.cjs",) if p in tree.file_hashes]
        ))),
        description="Browser app wiring test",
    )
    units["pkg:crash_inbox"] = TestUnit(
        unit_id="pkg:crash_inbox",
        category="packaging",
        os_set=("linux",),
        command=("bash", "-c", "cd packaging/crash-inbox && npm ci --ignore-scripts && npm test"),
        input_paths=tuple(sorted(tree.files_under("packaging/crash-inbox"))),
        description="Crash report inbox tests",
    )
    units["pkg:relay_js"] = TestUnit(
        unit_id="pkg:relay_js",
        category="packaging",
        os_set=("linux",),
        command=("bash", "-c", "cd packaging/relay && npm ci --ignore-scripts && node --test push.test.mjs connect.test.mjs"),
        input_paths=tuple(sorted(tree.files_under("packaging/relay"))),
        description="Relay JS unit tests",
    )
    units["pkg:relay_rust"] = TestUnit(
        unit_id="pkg:relay_rust",
        category="packaging",
        os_set=("linux",),
        command=("cargo", "test", "--locked", "--lib", "through_the_relay"),
        input_paths=tuple(sorted(set(rust_core_inputs + tree.files_under("packaging/relay")))),
        description="Relay Rust integration tests",
    )
    units["pkg:macos_unsigned_app"] = TestUnit(
        unit_id="pkg:macos_unsigned_app",
        category="packaging",
        os_set=("macos",),
        command=("bash", "packaging/macos/build-app.sh", "--unsigned"),
        input_paths=tuple(sorted(set(
            rust_core_inputs + tree.files_under("macos") + tree.files_under("shared") + tree.files_under("packaging/macos")
        ))),
        description="Unsigned macOS app bundle build",
    )
    units["pkg:macos_upgrade_test"] = TestUnit(
        unit_id="pkg:macos_upgrade_test",
        category="packaging",
        os_set=("macos",),
        command=("bash", "packaging/macos/upgrade-test.sh"),
        input_paths=tuple(sorted(set(
            rust_core_inputs + tree.files_under("macos") + tree.files_under("shared") + tree.files_under("packaging/macos")
        ))),
        description="macOS upgrade test",
    )
    units["eval:python_usability"] = TestUnit(
        unit_id="eval:python_usability",
        category="eval",
        os_set=("linux",),
        command=("bash", "-c", "cd eval && python3 -m unittest discover -s usability/tests -t . -p 'test_*.py' && python3 -m unittest genesis.test_json_verifier spike.test_spike tests.test_calibrate tests.test_eve_driver && (cd ../bench/models && python3 -m unittest test_score) && (cd ../bench/tts && python3 -m unittest test_metrics)"),
        input_paths=tuple(sorted(set(tree.files_under("eval") + tree.files_under("bench")))),
        description="Usability, verifier, spike, and bench tests",
    )
    units["eval:python_gate"] = TestUnit(
        unit_id="eval:python_gate",
        category="eval",
        os_set=("macos",),
        command=("bash", "-c", "cd eval && python -m unittest tests.test_adapter tests.test_check_gate tests.test_check_tasks tests.test_g7 tests.test_genesis_verifier tests.test_pass_rules tests.test_runner tests.test_scripts score.tests.test_score && python -m unittest discover -s containment -t . -p 'test_*.py'"),
        input_paths=tuple(sorted(tree.files_under("eval"))),
        description="Eval gate, runner, and containment tests",
    )
    units["docs:website"] = TestUnit(
        unit_id="docs:website",
        category="docs",
        os_set=("linux",),
        command=("node", "--test", "tests/website/*.test.mjs"),
        input_paths=tuple(sorted(set(tree.files_under("docs") + tree.files_under("tests/website")))),
        description="Website JS unit tests",
    )

    # Neural memory evaluation (cargo test --features neural --lib -- --ignored neural).
    # Informational job, but it is still a CI verdict: reuse only when its inputs match.
    units["rust:neural_eval"] = TestUnit(
        unit_id="rust:neural_eval",
        category="rust",
        os_set=("linux", "macos", "windows"),
        command=("cargo", "test", "--locked", "--features", "neural", "--lib", "--", "--ignored", "neural"),
        input_paths=tuple(rust_core_inputs),
        description="Memory evaluation with the neural model",
    )

    unknown = detect_unknown_files(tree)
    global_files = sorted(p for p in tree.file_hashes if is_global_invalidation_path(p))

    return RepoGraph(
        units=units,
        swift_deps=swift_deps,
        unknown_files=unknown,
        global_invalidation_files=global_files,
        rust_metadata_source=meta_source,
    )
