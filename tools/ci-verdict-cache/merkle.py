"""Deterministic content-addressed Merkle tree over a repository."""

from __future__ import annotations

import hashlib
import os
import stat
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple

IGNORED_DIRS: Set[str] = {
    ".git",
    ".ci-verdict-cache",
    ".anchor",
    ".sccache",
    "target",
    ".build",
    "DerivedData",
    "node_modules",
    "__pycache__",
    ".pytest_cache",
    ".venv",
    ".swiftpm",
}

IGNORED_FILES: Set[str] = {
    ".DS_Store",
    # In a linked git worktree ".git" is a pointer file, not a directory.
    ".git",
}


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def hash_file_entry(rel_path: str, abs_path: Path) -> Tuple[str, str]:
    """Hash a regular file or symlink deterministically.

    Returns (kind, sha256_hex) where kind is 'blob' or 'symlink'.
    Executable bit is included so chmod +x invalidates verdicts.
    """
    st = os.lstat(abs_path)
    if stat.S_ISLNK(st.st_mode):
        target = os.readlink(abs_path)
        h = hashlib.sha256()
        h.update(b"symlink\0")
        h.update(rel_path.encode("utf-8"))
        h.update(b"\0")
        h.update(target.encode("utf-8"))
        return ("symlink", h.hexdigest())

    exec_bit = "1" if (st.st_mode & 0o111) else "0"
    h = hashlib.sha256()
    h.update(b"blob\0")
    h.update(rel_path.encode("utf-8"))
    h.update(b"\0")
    h.update(exec_bit.encode("ascii"))
    h.update(b"\0")
    with open(abs_path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return ("blob", h.hexdigest())


@dataclass(frozen=True)
class MerkleTree:
    root_hash: str
    file_hashes: Dict[str, str]  # rel_posix_path -> sha256
    file_kinds: Dict[str, str]   # rel_posix_path -> 'blob' | 'symlink'
    dir_hashes: Dict[str, str]   # rel_posix_dir ("" for root) -> sha256

    def subset_hash(self, rel_paths: Iterable[str]) -> str:
        """Compute a deterministic Merkle hash over an explicit set of repo-relative paths.

        Paths not present in the tree are encoded as 'missing' so adding or removing
        a file always changes the hash.
        """
        h = hashlib.sha256()
        h.update(b"subset\0")
        for p in sorted(set(rel_paths)):
            if p in self.file_hashes:
                h.update(f"F:{p}:{self.file_kinds[p]}:{self.file_hashes[p]}\n".encode("utf-8"))
            elif p in self.dir_hashes:
                h.update(f"D:{p}:{self.dir_hashes[p]}\n".encode("utf-8"))
            else:
                h.update(f"M:{p}\n".encode("utf-8"))
        return h.hexdigest()

    def files_under(self, prefix: str) -> List[str]:
        """Return all tracked file paths under a directory prefix (or exact file)."""
        norm = prefix.strip("/")
        if not norm:
            return sorted(self.file_hashes.keys())
        p_slash = norm + "/"
        return sorted(
            p for p in self.file_hashes
            if p == norm or p.startswith(p_slash)
        )


def build_merkle_tree(
    repo_root: Path,
    extra_ignored_dirs: Optional[Set[str]] = None,
) -> MerkleTree:
    """Build a deterministic Merkle tree for all non-ignored files in repo_root."""
    root = repo_root.resolve()
    ignored_dirs = set(IGNORED_DIRS)
    if extra_ignored_dirs:
        ignored_dirs.update(extra_ignored_dirs)

    file_hashes: Dict[str, str] = {}
    file_kinds: Dict[str, str] = {}
    children_by_dir: Dict[str, List[Tuple[str, str, str]]] = {"": []}

    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        rel_dir = os.path.relpath(dirpath, root)
        rel_dir = "" if rel_dir == "." else rel_dir.replace(os.sep, "/")

        # Prune ignored directories deterministically
        dirnames[:] = sorted(
            d for d in dirnames
            if d not in ignored_dirs and not (rel_dir == "" and d.startswith(".ci-verdict-cache"))
        )
        children_by_dir.setdefault(rel_dir, [])

        for fname in sorted(filenames):
            if fname in IGNORED_FILES:
                continue
            rel_path = f"{rel_dir}/{fname}" if rel_dir else fname
            abs_path = Path(dirpath) / fname
            kind, digest = hash_file_entry(rel_path, abs_path)
            file_hashes[rel_path] = digest
            file_kinds[rel_path] = kind
            children_by_dir[rel_dir].append((fname, kind, digest))

    # Bottom-up directory hashing
    dir_hashes: Dict[str, str] = {}
    all_dirs = sorted(children_by_dir.keys(), key=lambda d: (d.count("/") + (1 if d else 0)), reverse=True)
    for d in all_dirs:
        entries = list(children_by_dir[d])
        # Attach child directory hashes
        prefix = f"{d}/" if d else ""
        for sub, sub_hash in dir_hashes.items():
            if not sub:
                continue
            if d == "" and "/" not in sub:
                entries.append((sub, "tree", sub_hash))
            elif d != "" and sub.startswith(prefix) and "/" not in sub[len(prefix):]:
                entries.append((sub[len(prefix):], "tree", sub_hash))
        entries.sort(key=lambda item: (item[0], item[1]))
        h = hashlib.sha256()
        h.update(b"tree\0")
        for name, kind, digest in entries:
            h.update(f"{name}:{kind}:{digest}\n".encode("utf-8"))
        dir_hashes[d] = h.hexdigest()

    return MerkleTree(
        root_hash=dir_hashes[""],
        file_hashes=file_hashes,
        file_kinds=file_kinds,
        dir_hashes=dir_hashes,
    )
