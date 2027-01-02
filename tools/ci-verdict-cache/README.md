# HERON-Project CI Verdict Cache (Layer 1)

Deterministic, content-addressed CI verdict cache (Layer 1 of the fast-CI plan).

## Why it lives here

- **Public repo self-containment:** `HERON-Project` is public; keeping the tool in `tools/ci-verdict-cache/` lets GitHub Actions and local contributors run it with zero private-repo deploy keys or external dependencies.
- **Zero compile bootstrap:** Written in Python 3 standard library only, so CI doesn't have to compile a Rust binary before deciding whether Rust needs to compile at all.
- **Cross-platform:** Runs identically on `ubuntu-22.04`, `macos-15`, and `windows-latest`.

## How it works

1. **Merkle tree (`merkle.py`):** Hashes every non-ignored file (path, executable bit, contents; symlinks by link target) and directory bottom-up with SHA-256.
2. **Dependency graph (`graph.py`):**
   - Rust targets from `cargo metadata --no-deps --format-version 1` (with filesystem fallback).
   - Swift package transitive dependency graph parsed directly from `Package.swift` files.
   - Packaging, installer smoke, browser, relay, eval, and website suites matching `.github/workflows/ci.yml`.
3. **Verdict keys (`cache.py`):** `SHA256(schema_version, unit_id, input_merkle_hash, global_invalidation_hash, command, tool_versions, os/arch/env_fingerprint)`.
4. **Standing always-run rule:** `rust:security_invariants`, `rust:bug_properties`, and `rust:lib_invariants_and_bug_props` (`tests/security_invariants.rs`, `src/invariants/*`, `src/bug_props/*`) are **always run** and never cached away.
5. **Fail-closed fallback:** Unknown file types or directories, changes to `Cargo.toml`/`Cargo.lock`/`build.rs`/`rust-toolchain*`/`.cargo/**`/`.github/workflows/ci.yml`/`tools/ci-verdict-cache/**`, toolchain or env changes, cache corruption, or hash/digest mismatch force a full CI run. Non-`Pass` verdicts are never reused.

## Usage

```bash
# Inspect plan locally
python3 tools/ci-verdict-cache/ci_verdict_cache.py plan --repo . --cache-dir .ci-verdict-cache

# Run uncached + always-run units and record verified passes
python3 tools/ci-verdict-cache/ci_verdict_cache.py run --repo . --cache-dir .ci-verdict-cache

# Run unit & fallback tests
python3 -m unittest discover -s tools/ci-verdict-cache -p 'test_*.py' -v
```
