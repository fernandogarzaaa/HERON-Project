"""Tamper-evident content-addressed verdict cache store + Wilson lower bound."""

from __future__ import annotations

import hashlib
import json
import math
import os
import platform
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

SCHEMA_VERSION = 1

RELEVANT_ENV_VARS: Tuple[str, ...] = (
    "HERON_TEST_BROWSER",
    "HERON_REQUIRE_SEATBELT",
    "HERON_TEST_ISOLATION",
    "CARGO_FEATURES",
    "RUSTFLAGS",
    "CARGO_TARGET_TRIPLE",
    "CARGO_PROFILE_TEST_DEBUG",
)


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def sha256_str(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def _probe_cmd(args: Sequence[str]) -> str:
    try:
        proc = subprocess.run(args, capture_output=True, text=True, timeout=10)
        if proc.returncode == 0:
            return (proc.stdout or proc.stderr).strip().splitlines()[0]
    except (OSError, subprocess.SubprocessError, IndexError):
        pass
    return "unavailable"


def collect_tool_versions(override: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    """Capture exact toolchain versions so any compiler/runtime upgrade invalidates verdicts."""
    if override is not None:
        return dict(override)
    versions = {
        "rustc": _probe_cmd(["rustc", "--version"]),
        "cargo": _probe_cmd(["cargo", "--version"]),
        "python3": f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}",
        "node": _probe_cmd(["node", "--version"]),
    }
    if sys.platform == "darwin":
        versions["swift"] = _probe_cmd(["swift", "--version"])
        versions["xcodebuild"] = _probe_cmd(["xcodebuild", "-version"])
    return versions


def collect_env_fingerprint(
    os_name: Optional[str] = None,
    env: Optional[Dict[str, str]] = None,
) -> Dict[str, Any]:
    src_env = os.environ if env is None else env
    norm_os = os_name or {
        "linux": "linux",
        "darwin": "macos",
        "win32": "windows",
    }.get(sys.platform, sys.platform)
    return {
        "os": norm_os,
        "arch": platform.machine(),
        "env": {k: src_env.get(k, "") for k in RELEVANT_ENV_VARS},
    }


def compute_verdict_key(
    unit_id: str,
    input_hash: str,
    command: Sequence[str],
    tool_versions: Dict[str, str],
    env_fingerprint: Dict[str, Any],
) -> str:
    payload = {
        "schema_version": SCHEMA_VERSION,
        "unit_id": unit_id,
        "input_hash": input_hash,
        "command": list(command),
        "tool_versions": tool_versions,
        "env_fingerprint": env_fingerprint,
    }
    return sha256_str(canonical_json(payload))


@dataclass(frozen=True)
class CacheLookup:
    status: str  # "HIT" | "MISS" | "CORRUPT" | "HASH_MISMATCH"
    reason: str
    entry: Optional[Dict[str, Any]] = None


class VerdictCache:
    """File-backed, tamper-evident content-addressed verdict cache.

    Fail-closed guarantee: any corrupt JSON, schema mismatch, missing field,
    digest tampering, or key/input mismatch returns CORRUPT or HASH_MISMATCH,
    which forces the caller to fall back to full CI.
    """

    def __init__(self, cache_dir: Path) -> None:
        self.cache_dir = cache_dir

    def _entry_path(self, verdict_key: str) -> Path:
        return self.cache_dir / "verdicts" / verdict_key[:2] / f"{verdict_key}.json"

    def _meta_path(self) -> Path:
        return self.cache_dir / "meta.json"

    @staticmethod
    def _compute_entry_digest(entry: Dict[str, Any]) -> str:
        body = {k: v for k, v in entry.items() if k != "entry_digest"}
        return sha256_str(canonical_json(body))

    def check_global_integrity(self) -> Optional[str]:
        """Verify cache directory metadata is not corrupted. Returns error string or None."""
        meta = self._meta_path()
        if not meta.exists():
            return self.scan_entries()
        try:
            data = json.loads(meta.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as e:
            return f"corrupt_meta:{e}"
        if not isinstance(data, dict) or data.get("schema_version") != SCHEMA_VERSION:
            return "schema_version_mismatch"
        expected = self._compute_entry_digest(data)
        if data.get("entry_digest") != expected:
            return "meta_hash_mismatch"
        return self.scan_entries()

    def scan_entries(self) -> Optional[str]:
        """Check every stored verdict file, including ones no unit looks up this run
        (for example an always-run unit). Any unreadable, malformed or tampered
        entry makes the whole cache untrusted, so the caller falls back to full CI.
        """
        root = self.cache_dir / "verdicts"
        if not root.exists():
            return None
        for path in sorted(root.rglob("*")):
            if path.is_dir() or path.suffix == ".tmp":
                continue
            if path.suffix != ".json":
                return f"unexpected_file:{path.name}"
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError) as e:
                return f"corrupt_entry:{path.name}:{e}"
            if not isinstance(data, dict) or data.get("schema_version") != SCHEMA_VERSION:
                return f"corrupt_entry:{path.name}:schema"
            for req in ("unit_id", "verdict_key", "input_hash", "verdict", "entry_digest"):
                if req not in data:
                    return f"corrupt_entry:{path.name}:missing_{req}"
            if data["entry_digest"] != self._compute_entry_digest(data):
                return f"entry_digest_mismatch:{path.name}"
            if path.stem != data["verdict_key"]:
                return f"entry_key_mismatch:{path.name}"
        return None

    def get(self, unit_id: str, verdict_key: str, expected_input_hash: str) -> CacheLookup:
        path = self._entry_path(verdict_key)
        if not path.exists():
            return CacheLookup(status="MISS", reason="not_in_cache")
        try:
            raw = path.read_text(encoding="utf-8")
            data = json.loads(raw)
        except (OSError, json.JSONDecodeError) as e:
            return CacheLookup(status="CORRUPT", reason=f"invalid_json:{e}")

        if not isinstance(data, dict):
            return CacheLookup(status="CORRUPT", reason="entry_not_object")
        if data.get("schema_version") != SCHEMA_VERSION:
            return CacheLookup(status="CORRUPT", reason="schema_version_mismatch")

        required = ("unit_id", "verdict_key", "input_hash", "verdict", "entry_digest")
        for req in required:
            if req not in data:
                return CacheLookup(status="CORRUPT", reason=f"missing_field:{req}")

        recomputed = self._compute_entry_digest(data)
        if data["entry_digest"] != recomputed:
            return CacheLookup(status="HASH_MISMATCH", reason="entry_digest_mismatch")
        if data["verdict_key"] != verdict_key:
            return CacheLookup(status="HASH_MISMATCH", reason="verdict_key_mismatch")
        if data["unit_id"] != unit_id:
            return CacheLookup(status="HASH_MISMATCH", reason="unit_id_mismatch")
        if data["input_hash"] != expected_input_hash:
            return CacheLookup(status="HASH_MISMATCH", reason="input_hash_mismatch")

        if data["verdict"] != "Pass":
            return CacheLookup(status="MISS", reason=f"non_pass_verdict:{data['verdict']}", entry=data)

        return CacheLookup(status="HIT", reason="verified_pass", entry=data)

    def put(
        self,
        unit_id: str,
        verdict_key: str,
        input_hash: str,
        verdict: str,
        duration_ms: int,
        commit_sha: str = "",
        global_root_hash: str = "",
    ) -> Path:
        if verdict not in ("Pass", "Fail", "Inconclusive"):
            raise ValueError(f"Invalid verdict: {verdict}")
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        # Ensure meta.json exists with valid digest
        meta = self._meta_path()
        if not meta.exists():
            meta_obj: Dict[str, Any] = {
                "schema_version": SCHEMA_VERSION,
                "created_utc": datetime.now(timezone.utc).isoformat(),
            }
            meta_obj["entry_digest"] = self._compute_entry_digest(meta_obj)
            meta.write_text(json.dumps(meta_obj, indent=2, sort_keys=True) + "\n", encoding="utf-8")

        entry: Dict[str, Any] = {
            "schema_version": SCHEMA_VERSION,
            "unit_id": unit_id,
            "verdict_key": verdict_key,
            "input_hash": input_hash,
            "verdict": verdict,
            "duration_ms": int(duration_ms),
            "timestamp_utc": datetime.now(timezone.utc).isoformat(),
            "commit_sha": commit_sha,
            "global_root_hash": global_root_hash,
        }
        entry["entry_digest"] = self._compute_entry_digest(entry)

        path = self._entry_path(verdict_key)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(entry, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.replace(tmp, path)
        return path


def wilson_lower_bound(successes: int, total: int, z: float = 1.959963984540054) -> float:
    """Two-sided 95% (default z=1.96) Wilson score lower bound for agreement rate."""
    if total <= 0:
        return 0.0
    p = successes / total
    z2 = z * z
    denom = 1.0 + z2 / total
    center = p + z2 / (2.0 * total)
    margin = z * math.sqrt((p * (1.0 - p) + z2 / (4.0 * total)) / total)
    return max(0.0, (center - margin) / denom)
