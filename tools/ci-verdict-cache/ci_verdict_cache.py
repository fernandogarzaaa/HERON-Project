#!/usr/bin/env python3
"""Layer 1 content-addressed CI verdict cache for HERON-Project.

Deterministic, zero model calls, fail-closed:
- Hashes the repository as a SHA-256 Merkle tree.
- Computes affected test units from cargo metadata + Package.swift + CI graph.
- Keys each verdict on (input Merkle hash, global invalidation hash, command,
  tool versions, OS/arch/env fingerprint).
- Always runs security invariants and bug properties (never cached away).
- Falls back to full CI on unknown files, global config/lock/toolchain/env
  changes, cache corruption, or hash mismatch.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from cache import (
    VerdictCache,
    collect_env_fingerprint,
    collect_tool_versions,
    compute_verdict_key,
    wilson_lower_bound,
)
from graph import (
    ALWAYS_RUN_UNITS,
    RepoGraph,
    TestUnit,
    build_repo_graph,
    is_global_invalidation_path,
)
from merkle import MerkleTree, build_merkle_tree
from func_library import select_affected_tests as select_stage2a_tests


@dataclass
class UnitPlan:
    unit_id: str
    category: str
    action: str  # "RUN" | "ALWAYS_RUN" | "CACHE_HIT" | "FALLBACK_RUN"
    reason: str
    verdict_key: str
    input_hash: str
    command: List[str]


@dataclass
class ExecutionPlan:
    os_name: str
    merkle_root: str
    global_invalidation_hash: str
    fallback_full_ci: bool
    fallback_reasons: List[str]
    tool_versions: Dict[str, str]
    env_fingerprint: Dict[str, Any]
    units: List[UnitPlan]
    counts: Dict[str, int]
    github_outputs: Dict[str, str] = field(default_factory=dict)


def _git_changed_files(repo_root: Path, base_ref: str) -> Optional[List[str]]:
    try:
        proc = subprocess.run(
            ["git", "-C", str(repo_root), "diff", "--name-only", f"{base_ref}...HEAD"],
            capture_output=True,
            text=True,
            timeout=20,
        )
        if proc.returncode != 0:
            proc = subprocess.run(
                ["git", "-C", str(repo_root), "diff", "--name-only", base_ref, "HEAD"],
                capture_output=True,
                text=True,
                timeout=20,
            )
        if proc.returncode == 0:
            return [line.strip() for line in proc.stdout.splitlines() if line.strip()]
    except (OSError, subprocess.SubprocessError):
        pass
    return None


def _git_head_sha(repo_root: Path) -> str:
    try:
        proc = subprocess.run(
            ["git", "-C", str(repo_root), "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            timeout=10,
        )
        if proc.returncode == 0:
            return proc.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    return ""


def _compute_unit_input_hash(tree: MerkleTree, unit: TestUnit, global_hash: str) -> str:
    """Combine unit's own input subtree hash with the global invalidation hash."""
    own_hash = tree.subset_hash(unit.input_paths)
    return f"{own_hash}:{global_hash}"


def make_plan(
    repo_root: Path,
    cache_dir: Path,
    os_name: Optional[str] = None,
    base_ref: Optional[str] = None,
    tool_versions_override: Optional[Dict[str, str]] = None,
    env_override: Optional[Dict[str, str]] = None,
    func_lib_dir: Optional[Path] = None,
) -> Tuple[ExecutionPlan, MerkleTree, RepoGraph]:
    tree = build_merkle_tree(repo_root)
    graph = build_repo_graph(repo_root, tree)
    cache = VerdictCache(cache_dir)

    tool_versions = collect_tool_versions(tool_versions_override)
    env_fp = collect_env_fingerprint(os_name=os_name, env=env_override)
    norm_os = env_fp["os"]

    fallback_reasons: List[str] = []

    # 1. Fail-closed on unknown files
    if graph.unknown_files:
        for uf in graph.unknown_files[:10]:
            fallback_reasons.append(f"unknown_file:{uf}")
        if len(graph.unknown_files) > 10:
            fallback_reasons.append(f"unknown_files_more:{len(graph.unknown_files) - 10}")

    # 2. Fail-closed on global cache metadata corruption
    meta_err = cache.check_global_integrity()
    if meta_err:
        fallback_reasons.append(f"cache_integrity:{meta_err}")

    # 3. Fail-closed if base_ref diff touches global invalidation files
    if base_ref:
        changed = _git_changed_files(repo_root, base_ref)
        if changed is None:
            fallback_reasons.append(f"git_diff_failed:{base_ref}")
        else:
            for ch in changed:
                if is_global_invalidation_path(ch):
                    fallback_reasons.append(f"global_change:{ch}")

    global_hash = tree.subset_hash(graph.global_invalidation_files)

    # First pass: inspect every unit's cache status for this OS
    provisional: List[Tuple[TestUnit, str, str, str, str]] = []
    for unit_id in sorted(graph.units.keys()):
        unit = graph.units[unit_id]
        if norm_os not in unit.os_set:
            continue
        in_hash = _compute_unit_input_hash(tree, unit, global_hash)
        vkey = compute_verdict_key(unit.unit_id, in_hash, unit.command, tool_versions, env_fp)

        if unit.always_run or unit.unit_id in ALWAYS_RUN_UNITS:
            provisional.append((unit, in_hash, vkey, "ALWAYS_RUN", "standing_rule_always_run"))
            continue

        lookup = cache.get(unit.unit_id, vkey, in_hash)
        if lookup.status in ("CORRUPT", "HASH_MISMATCH"):
            fallback_reasons.append(f"cache_{lookup.status.lower()}:{unit.unit_id}:{lookup.reason}")
            provisional.append((unit, in_hash, vkey, "FALLBACK_RUN", lookup.reason))
        elif lookup.status == "HIT":
            provisional.append((unit, in_hash, vkey, "CACHE_HIT", "verified_pass"))
        else:
            provisional.append((unit, in_hash, vkey, "RUN", lookup.reason))

    fallback_full_ci = len(fallback_reasons) > 0
    unit_plans: List[UnitPlan] = []
    counts = {"CACHE_HIT": 0, "RUN": 0, "ALWAYS_RUN": 0, "FALLBACK_RUN": 0}

    for unit, in_hash, vkey, action, reason in provisional:
        if fallback_full_ci and action == "CACHE_HIT":
            action = "FALLBACK_RUN"
            reason = f"fallback_full_ci:{fallback_reasons[0]}"
        counts[action] = counts.get(action, 0) + 1
        unit_plans.append(
            UnitPlan(
                unit_id=unit.unit_id,
                category=unit.category,
                action=action,
                reason=reason,
                verdict_key=vkey,
                input_hash=in_hash,
                command=list(unit.command),
            )
        )

    # Compute GitHub Actions step-level outputs (fail-closed booleans)
    def _any_run(pred) -> str:
        if fallback_full_ci:
            return "true"
        for up in unit_plans:
            if pred(up) and up.action != "CACHE_HIT":
                return "true"
        return "false"

    swift_to_run = [
        up.unit_id.split(":", 1)[1]
        for up in unit_plans
        if up.category == "swift" and (fallback_full_ci or up.action != "CACHE_HIT")
    ]
    rust_tests_to_run = [
        up.unit_id.split(":", 2)[2]
        for up in unit_plans
        if up.unit_id.startswith("rust:test:") and (fallback_full_ci or up.action != "CACHE_HIT")
    ]

    # Stage 2a: function-level narrowing for rust:lib (fail-closed)
    rust_lib_narrowed = "false"
    rust_lib_filters = ""
    stage2a_reasons: List[str] = []
    run_rust_lib_flag = _any_run(lambda u: u.unit_id == "rust:lib") == "true"
    if run_rust_lib_flag and not fallback_full_ci and func_lib_dir is not None and (func_lib_dir / "manifest.json").exists():
        # Verify no non-.rs input of rust:lib (e.g., include_str!/include_bytes! assets) changed
        non_rs_changed = False
        if base_ref:
            changed = _git_changed_files(repo_root, base_ref) or []
            rust_lib_unit = graph.units.get("rust:lib")
            rust_inputs = set(rust_lib_unit.input_paths) if rust_lib_unit else set()
            for ch in changed:
                if ch in rust_inputs and not ch.endswith(".rs"):
                    non_rs_changed = True
                    stage2a_reasons.append(f"non_rs_rust_input:{ch}")
                    break
        if not non_rs_changed:
            sel = select_stage2a_tests(repo_root, func_lib_dir)
            if not sel["fallback_full_crate"]:
                sel_lib = sel["selected_lib_tests"]
                tot_lib = max(1, sel["total_lib_tests"])
                if len(sel_lib) <= int(tot_lib * 0.5):
                    rust_lib_narrowed = "true"
                    filters = list(sel["always_run_lib_prefixes"]) + list(sel_lib)
                    rust_lib_filters = " ".join(filters)
                else:
                    stage2a_reasons.append(f"too_many_selected:{len(sel_lib)}/{tot_lib}")
            else:
                stage2a_reasons.extend(sel["fallback_reasons"][:3])

    gh_outputs = {
        "rust_lib_narrowed": rust_lib_narrowed,
        "rust_lib_filters": rust_lib_filters,
        "fallback_full_ci": "true" if fallback_full_ci else "false",
        "merkle_root": tree.root_hash,
        "run_rust_lib": _any_run(lambda u: u.unit_id == "rust:lib"),
        "run_rust_all": _any_run(lambda u: u.unit_id == "rust:lib" or u.unit_id.startswith("rust:test:")),
        "rust_tests_to_run": " ".join(rust_tests_to_run),
        "run_rust_clippy": _any_run(lambda u: u.unit_id == "rust:clippy"),
        "run_swift": "true" if swift_to_run else "false",
        "swift_packages_to_run": " ".join(swift_to_run),
        "run_swift_dto_parity": _any_run(lambda u: u.unit_id == "rust:test:swift_dto_parity"),
        "run_security_invariants": "true",  # ALWAYS true
        "run_eval_replay": _any_run(lambda u: u.unit_id == "rust:test:eval_replay"),
        "run_pkg_ios_review": _any_run(lambda u: u.unit_id == "pkg:ios_review"),
        "run_pkg_linux_install": _any_run(lambda u: u.unit_id == "pkg:linux_install_smoke"),
        "run_pkg_server_setup": _any_run(lambda u: u.unit_id == "pkg:server_setup_smoke"),
        "run_pkg_meeting_server": _any_run(lambda u: u.unit_id == "pkg:meeting_server_smoke"),
        "run_pkg_windows_install": _any_run(lambda u: u.unit_id == "pkg:windows_install_smoke"),
        "run_pkg_mac_identity": _any_run(lambda u: u.unit_id == "pkg:mac_install_and_identity"),
        "run_pkg_vm": _any_run(lambda u: u.unit_id == "pkg:vm"),
        "run_pkg_linux_server": _any_run(lambda u: u.unit_id == "pkg:linux_server_smoke"),
        "run_pkg_browser_app": _any_run(lambda u: u.unit_id == "pkg:browser_app"),
        "run_pkg_crash_inbox": _any_run(lambda u: u.unit_id == "pkg:crash_inbox"),
        "run_pkg_relay_js": _any_run(lambda u: u.unit_id == "pkg:relay_js"),
        "run_pkg_relay_rust": _any_run(lambda u: u.unit_id == "pkg:relay_rust"),
        "run_pkg_macos_unsigned": _any_run(lambda u: u.unit_id == "pkg:macos_unsigned_app"),
        "run_pkg_macos_upgrade": _any_run(lambda u: u.unit_id == "pkg:macos_upgrade_test"),
        "run_eval_python": _any_run(lambda u: u.category == "eval"),
        "run_docs_website": _any_run(lambda u: u.unit_id == "docs:website"),
        "run_neural_eval": _any_run(lambda u: u.unit_id == "rust:neural_eval"),
    }

    plan = ExecutionPlan(
        os_name=norm_os,
        merkle_root=tree.root_hash,
        global_invalidation_hash=global_hash,
        fallback_full_ci=fallback_full_ci,
        fallback_reasons=fallback_reasons,
        tool_versions=tool_versions,
        env_fingerprint=env_fp,
        units=unit_plans,
        counts=counts,
        github_outputs=gh_outputs,
    )
    return plan, tree, graph


def _write_github_output(outputs: Dict[str, str], output_file: Optional[str]) -> None:
    if not output_file:
        return
    with open(output_file, "a", encoding="utf-8") as f:
        for k, v in sorted(outputs.items()):
            f.write(f"{k}={v}\n")


def cmd_plan(args: argparse.Namespace) -> int:
    plan, _, _ = make_plan(
        repo_root=Path(args.repo),
        cache_dir=Path(args.cache_dir),
        os_name=args.os,
        base_ref=args.base_ref,
        func_lib_dir=Path(args.func_lib) if getattr(args, "func_lib", None) else None,
    )
    if args.github_output:
        _write_github_output(plan.github_outputs, args.github_output)

    if args.json:
        print(json.dumps(asdict(plan), indent=2, sort_keys=True))
    else:
        print(f"Merkle root: {plan.merkle_root[:16]}... | OS: {plan.os_name}")
        print(f"Fallback full CI: {plan.fallback_full_ci} {plan.fallback_reasons}")
        print(f"Summary: {plan.counts}")
        for u in plan.units:
            print(f"  [{u.action:12s}] {u.unit_id:36s} ({u.reason})")
    return 0


def cmd_record(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo)
    cache_dir = Path(args.cache_dir)
    plan, tree, _ = make_plan(
        repo_root=repo_root,
        cache_dir=cache_dir,
        os_name=args.os,
    )
    cache = VerdictCache(cache_dir)
    commit_sha = _git_head_sha(repo_root)
    unit_map = {u.unit_id: u for u in plan.units}

    targets = list(args.units)
    if args.all_matching_prefix:
        for uid in sorted(unit_map.keys()):
            if uid.startswith(args.all_matching_prefix):
                targets.append(uid)

    recorded = 0
    for uid in sorted(set(targets)):
        if uid not in unit_map:
            print(f"Warning: unknown unit for OS {plan.os_name}: {uid}", file=sys.stderr)
            continue
        up = unit_map[uid]
        cache.put(
            unit_id=up.unit_id,
            verdict_key=up.verdict_key,
            input_hash=up.input_hash,
            verdict=args.verdict,
            duration_ms=args.duration_ms,
            commit_sha=commit_sha,
            global_root_hash=tree.root_hash,
        )
        recorded += 1

    if args.json:
        print(json.dumps({"recorded": recorded, "verdict": args.verdict, "merkle_root": tree.root_hash}))
    else:
        print(f"Recorded {recorded} verdict(s) as {args.verdict} (root={tree.root_hash[:12]})")
    return 0


def cmd_run(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo)
    cache_dir = Path(args.cache_dir)
    plan, tree, _ = make_plan(
        repo_root=repo_root,
        cache_dir=cache_dir,
        os_name=args.os,
        base_ref=args.base_ref,
    )
    cache = VerdictCache(cache_dir)
    commit_sha = _git_head_sha(repo_root)

    selected_filter = set(args.unit) if args.unit else None
    results: List[Dict[str, Any]] = []
    any_failed = False

    for up in plan.units:
        if selected_filter and up.unit_id not in selected_filter and up.action != "ALWAYS_RUN":
            continue
        if up.action == "CACHE_HIT":
            results.append({"unit_id": up.unit_id, "action": "CACHE_HIT", "verdict": "Pass", "duration_ms": 0})
            continue

        if args.dry_run:
            results.append({"unit_id": up.unit_id, "action": f"DRY_{up.action}", "verdict": "Inconclusive", "duration_ms": 0})
            continue

        t0 = time.monotonic()
        proc = subprocess.run(up.command, cwd=str(repo_root))
        dur_ms = int((time.monotonic() - t0) * 1000)
        verdict = "Pass" if proc.returncode == 0 else "Fail"
        if verdict != "Pass":
            any_failed = True

        # Only record Pass verdicts for cacheable units (always_run still logged, never skipped)
        cache.put(
            unit_id=up.unit_id,
            verdict_key=up.verdict_key,
            input_hash=up.input_hash,
            verdict=verdict,
            duration_ms=dur_ms,
            commit_sha=commit_sha,
            global_root_hash=tree.root_hash,
        )
        results.append({
            "unit_id": up.unit_id,
            "action": up.action,
            "verdict": verdict,
            "exit_code": proc.returncode,
            "duration_ms": dur_ms,
        })

    if args.json:
        print(json.dumps({"fallback_full_ci": plan.fallback_full_ci, "results": results}, indent=2))
    else:
        for r in results:
            print(f"[{r['action']:12s}] {r['unit_id']:36s} -> {r['verdict']} ({r['duration_ms']}ms)")
    return 1 if any_failed else 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="HERON-Project Layer 1 content-addressed CI verdict cache")
    sub = p.add_subparsers(dest="cmd", required=True)

    p_plan = sub.add_parser("plan", help="Compute Merkle tree, affected units, and cache hits")
    p_plan.add_argument("--repo", default=".", help="Path to repo root")
    p_plan.add_argument("--cache-dir", default=".ci-verdict-cache", help="Path to verdict cache directory")
    p_plan.add_argument("--func-lib", default=None, help="Optional Stage 2a .anchor/library directory")
    p_plan.add_argument("--os", choices=["linux", "macos", "windows"], default=None)
    p_plan.add_argument("--base-ref", default=None, help="Optional git base ref for global invalidation check")
    p_plan.add_argument("--github-output", default=None, help="Path to $GITHUB_OUTPUT file")
    p_plan.add_argument("--json", action="store_true")
    p_plan.set_defaults(func=cmd_plan)

    p_rec = sub.add_parser("record", help="Record verified verdict(s) into the cache")
    p_rec.add_argument("--repo", default=".")
    p_rec.add_argument("--cache-dir", default=".ci-verdict-cache")
    p_rec.add_argument("--os", choices=["linux", "macos", "windows"], default=None)
    p_rec.add_argument("--verdict", choices=["Pass", "Fail", "Inconclusive"], required=True)
    p_rec.add_argument("--duration-ms", type=int, default=0)
    p_rec.add_argument("--unit", dest="units", action="append", default=[])
    p_rec.add_argument("--all-matching-prefix", default=None)
    p_rec.add_argument("--json", action="store_true")
    p_rec.set_defaults(func=cmd_record)

    p_run = sub.add_parser("run", help="Execute uncached + always-run units and record verdicts")
    p_run.add_argument("--repo", default=".")
    p_run.add_argument("--cache-dir", default=".ci-verdict-cache")
    p_run.add_argument("--os", choices=["linux", "macos", "windows"], default=None)
    p_run.add_argument("--base-ref", default=None)
    p_run.add_argument("--unit", action="append", default=[])
    p_run.add_argument("--dry-run", action="store_true")
    p_run.add_argument("--json", action="store_true")
    p_run.set_defaults(func=cmd_run)

    return p


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
