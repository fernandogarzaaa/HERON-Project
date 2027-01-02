#!/usr/bin/env python3
"""Stage 2a: Derived, rebuildable, hash-verified function-level test selection library.

Lives in .anchor/library/ (derived and gitignored, rebuildable from source +
cargo-llvm-cov coverage). Stores:
  - manifest.json  : schema version, tool versions, per-file hashes, SHA-256 digests
  - functions.json : per-file skeleton hashes + per-function AST metadata & body hashes
  - callgraph.json : static call graph refined with real cargo-llvm-cov coverage
  - coverage.json  : raw per-target function coverage imported from cargo-llvm-cov --json
  - verdicts.json  : per-function pass verdicts keyed by content hash + env

Soundness / fail-closed rules:
  - Any change outside judgeable function bodies (structs, enums, traits, consts,
    statics, use imports, macro_rules!, function signatures, build.rs, Cargo.toml,
    Cargo.lock, include_str!/include_bytes!, features, env!) falls back to full crate tests.
  - Any change to an unjudgeable function (unsafe, extern/FFI, const fn, macro_rules!,
    include_str/include_bytes/env!/cfg!, generic trait impl, or implicit std/serde trait
    impl like Display/Debug/From/Serialize/Deserialize/Drop/Deref) falls back to full crate tests.
  - Any corrupt, missing, or tampered library file falls back to full crate tests.
  - Standing rule: tests/security_invariants.rs, tests/bug_properties.rs, src/invariants/*,
    and src/bug_props/* ALWAYS run and are never skipped.
"""
from __future__ import annotations

import argparse
from collections import deque
from dataclasses import dataclass, field
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

SCHEMA_VERSION = "heron-func-lib-v1"

# Traits whose methods are frequently invoked implicitly (format!, serde, ?, *, drop, ==, clone)
# without an explicit .method() call site in source. Any edit to an impl of these falls back.
IMPLICIT_TRAITS: Set[str] = {
    "Display", "Debug", "Default", "Clone", "Copy", "PartialEq", "Eq",
    "PartialOrd", "Ord", "Hash", "From", "Into", "TryFrom", "TryInto",
    "AsRef", "AsMut", "Borrow", "BorrowMut", "Deref", "DerefMut", "Drop",
    "Serialize", "Deserialize", "Error", "Iterator", "IntoIterator",
    "ExactSizeIterator", "DoubleEndedIterator", "Future", "Stream",
    "Read", "Write", "BufRead", "Seek", "Index", "IndexMut",
    "Add", "Sub", "Mul", "Div", "Rem", "Neg", "Not", "BitAnd", "BitOr", "BitXor",
    "FromStr", "ToString", "Send", "Sync", "Unpin", "Fn", "FnMut", "FnOnce",
}

RUST_KEYWORDS: Set[str] = {
    "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
    "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop",
    "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self",
    "static", "struct", "super", "trait", "true", "type", "unsafe", "use",
    "where", "while", "abstract", "become", "box", "do", "final", "macro",
    "override", "priv", "try", "typeof", "unsized", "virtual", "yield",
}

UNJUDGEABLE_MACROS: Set[str] = {
    "include_str", "include_bytes", "include", "env", "option_env", "cfg",
    "macro_rules", "concat", "file", "line", "column", "module_path",
}

GLOBAL_CRATE_FILES: Set[str] = {
    "Cargo.toml", "Cargo.lock", "build.rs", "rust-toolchain", "rust-toolchain.toml",
    ".github/workflows/ci.yml",
}

ALWAYS_RUN_TEST_PREFIXES: Tuple[str, ...] = (
    "invariants::",
    "bug_props::",
)
ALWAYS_RUN_INTEGRATION_TESTS: Tuple[str, ...] = (
    "security_invariants",
    "bug_properties",
)


def sha256_str(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def sha256_bytes(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


# ---------------------------------------------------------------------------
# Rust Tokenizer (handles nested block comments, raw strings, char vs lifetime)
# ---------------------------------------------------------------------------

@dataclass
class Token:
    kind: str   # "IDENT", "PUNCT", "STR", "NUM", "CHAR"
    val: str
    line: int


def tokenize_rust(source: str) -> List[Token]:
    tokens: List[Token] = []
    n = len(source)
    i = 0
    line = 1
    while i < n:
        ch = source[i]
        # Whitespace
        if ch in " \t\r\n":
            if ch == "\n":
                line += 1
            i += 1
            continue
        # Line comment
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            i += 2
            while i < n and source[i] != "\n":
                i += 1
            continue
        # Nested block comment
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if source[i] == "\n":
                    line += 1
                    i += 1
                elif source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    i += 2
                elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            continue
        # Raw string: r"...", r#"..."#, br#"..."#, cr#"..."#
        if ch in "rbc":
            j = i
            if ch in "bc" and j + 1 < n and source[j + 1] == "r":
                j += 1
            if source[j] == "r":
                k = j + 1
                hashes = 0
                while k < n and source[k] == "#":
                    hashes += 1
                    k += 1
                if k < n and source[k] == '"':
                    start_line = line
                    k += 1
                    end_seq = '"' + ("#" * hashes)
                    end_pos = source.find(end_seq, k)
                    if end_pos == -1:
                        line += source[k:].count("\n")
                        tokens.append(Token("STR", source[i:], start_line))
                        i = n
                    else:
                        end_idx = end_pos + len(end_seq)
                        line += source[k:end_idx].count("\n")
                        tokens.append(Token("STR", source[i:end_idx], start_line))
                        i = end_idx
                    continue
        # Byte/C string literal b"..." or c"..."
        if ch in "bc" and i + 1 < n and source[i + 1] == '"':
            start_line = line
            j = i + 2
            while j < n:
                if source[j] == "\\":
                    if j + 1 < n and source[j + 1] == "\n":
                        line += 1
                    j += 2
                    continue
                if source[j] == "\n":
                    line += 1
                if source[j] == '"':
                    j += 1
                    break
                j += 1
            tokens.append(Token("STR", source[i:j], start_line))
            i = j
            continue
        # Normal string literal
        if ch == '"':
            start_line = line
            j = i + 1
            while j < n:
                if source[j] == "\\":
                    if j + 1 < n and source[j + 1] == "\n":
                        line += 1
                    j += 2
                    continue
                if source[j] == "\n":
                    line += 1
                if source[j] == '"':
                    j += 1
                    break
                j += 1
            tokens.append(Token("STR", source[i:j], start_line))
            i = j
            continue
        # Byte char literal b'x'
        if ch == "b" and i + 1 < n and source[i + 1] == "'":
            start_line = line
            j = i + 2
            if j < n and source[j] == "\\":
                j += 2
            while j < n and source[j] != "'" and source[j] != "\n":
                j += 1
            if j < n and source[j] == "'":
                j += 1
            tokens.append(Token("CHAR", source[i:j], start_line))
            i = j
            continue
        # Char literal vs lifetime
        if ch == "'":
            start_line = line
            # Check char literal: 'x', '\n', '\x41', '\u{...}'
            if i + 1 < n and source[i + 1] == "\\":
                j = i + 2
                while j < n and source[j] != "'" and source[j] != "\n":
                    j += 1
                if j < n and source[j] == "'":
                    j += 1
                    tokens.append(Token("CHAR", source[i:j], start_line))
                    i = j
                    continue
            elif i + 2 < n and source[i + 2] == "'":
                tokens.append(Token("CHAR", source[i:i + 3], start_line))
                i += 3
                continue
            # Lifetime: 'ident
            j = i + 1
            while j < n and (source[j].isalnum() or source[j] == "_"):
                j += 1
            tokens.append(Token("PUNCT", source[i:j], start_line))
            i = j
            continue
        # Identifier or raw identifier r#ident
        if ch == "r" and i + 1 < n and source[i + 1] == "#" and i + 2 < n and (source[i + 2].isalpha() or source[i + 2] == "_"):
            j = i + 2
            while j < n and (source[j].isalnum() or source[j] == "_"):
                j += 1
            tokens.append(Token("IDENT", source[i + 2:j], line))
            i = j
            continue
        if ch.isalpha() or ch == "_":
            j = i + 1
            while j < n and (source[j].isalnum() or source[j] == "_"):
                j += 1
            tokens.append(Token("IDENT", source[i:j], line))
            i = j
            continue
        # Number
        if ch.isdigit():
            j = i + 1
            while j < n and (source[j].isalnum() or source[j] in "_."):
                if source[j] == "." and j + 1 < n and (source[j + 1] == "." or source[j + 1].isalpha()):
                    break
                j += 1
            tokens.append(Token("NUM", source[i:j], line))
            i = j
            continue
        # Multi-char punctuation
        if i + 1 < n and source[i:i + 2] in ("::", "->", "=>", "..", "==", "!=", "<=", ">=", "&&", "||", "+=", "-=", "*=", "/="):
            tokens.append(Token("PUNCT", source[i:i + 2], line))
            i += 2
            continue
        tokens.append(Token("PUNCT", ch, line))
        i += 1
    return tokens


# ---------------------------------------------------------------------------
# Rust Item / Function Parser
# ---------------------------------------------------------------------------

def _file_to_base_mod(rel_path: str) -> Tuple[str, bool]:
    """Convert 'src/foo/bar.rs' -> ('foo::bar', False); 'tests/axiom.rs' -> ('tests::axiom', True)."""
    if rel_path.startswith("tests/"):
        stem = Path(rel_path).stem
        return f"tests::{stem}", True
    p = rel_path[4:] if rel_path.startswith("src/") else rel_path
    if p in ("lib.rs", "main.rs"):
        return "", False
    if p.endswith("/mod.rs"):
        p = p[:-7]
    elif p.endswith(".rs"):
        p = p[:-3]
    return p.replace("/", "::"), False


def _find_matching(tokens: List[Token], idx: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    n = len(tokens)
    i = idx
    while i < n:
        v = tokens[i].val
        if v == open_ch:
            depth += 1
        elif v == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return n - 1


def _parse_attrs_text(attr_tokens: List[List[Token]]) -> Tuple[bool, bool, bool]:
    """Return (is_test, is_cfg_test, has_unjudgeable_attr)."""
    is_test = False
    is_cfg_test = False
    unjudgeable = False
    for at in attr_tokens:
        joined = "".join(t.val for t in at)
        if joined in ("#[test]", "#[core::prelude::v1::test]") or joined.endswith("::test]") or "tokio::test" in joined or "rstest" in joined:
            is_test = True
        if joined == "#[cfg(test)]":
            is_cfg_test = True
        elif joined.startswith("#[cfg(") or joined.startswith("#[cfg_attr("):
            unjudgeable = True
        if any(k in joined for k in ("no_mangle", "export_name", "macro_export", "proc_macro", "link_section")):
            unjudgeable = True
    return is_test, is_cfg_test, unjudgeable


def _extract_body_calls_and_risks(body_tokens: List[Token]) -> Tuple[List[str], List[str], List[str]]:
    """Return (direct_and_path_calls, method_calls, unjudgeable_reasons)."""
    calls: Set[str] = set()
    methods: Set[str] = set()
    risks: Set[str] = set()
    n = len(body_tokens)
    for i, tok in enumerate(body_tokens):
        if tok.kind == "IDENT":
            v = tok.val
            if v == "unsafe":
                risks.add("unsafe_block")
            elif v == "extern":
                risks.add("extern_ffi")
            elif v == "macro_rules":
                risks.add("macro_rules")
            # Macro invocation: ident!
            if i + 1 < n and body_tokens[i + 1].val == "!":
                if v in UNJUDGEABLE_MACROS:
                    risks.add(f"macro:{v}")
            # Method call: .ident( or .ident::<
            if i > 0 and body_tokens[i - 1].val == ".":
                if i + 1 < n and body_tokens[i + 1].val in ("(", "::"):
                    methods.add(v)
            elif v not in RUST_KEYWORDS:
                # Direct call, qualified path segment, or function reference
                # Collect qualified path like a::b::c when followed by ( or standalone ident
                if i + 1 < n and body_tokens[i + 1].val == "::":
                    parts = [v]
                    j = i + 1
                    while j + 1 < n and body_tokens[j].val == "::" and body_tokens[j + 1].kind == "IDENT":
                        parts.append(body_tokens[j + 1].val)
                        j += 2
                    if len(parts) >= 2:
                        calls.add("::".join(parts))
                        calls.add(parts[-1])
                else:
                    calls.add(v)
    return sorted(calls), sorted(methods), sorted(risks)



def discover_cfg_test_files(repo_root: Path, rs_paths: Sequence[str]) -> Set[str]:
    """Find .rs files declared as external #[cfg(test)] modules via #[cfg(test)] mod foo;."""
    rs_set = set(rs_paths)
    cfg_files: Set[str] = set()
    # Match #[cfg(test)] followed by optional visibility/attributes and mod <name>;
    pat = re.compile(r"#\[cfg\(test\)\]\s*(?:#\[[^\]]*\]\s*)*(?:pub(?:\([^)]*\))?\s+)?mod\s+([A-Za-z_][A-Za-z0-9_]*)\s*;")
    for rel in rs_paths:
        try:
            src = (repo_root / rel).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        p = Path(rel)
        # Module directory for src/foo/mod.rs or src/lib.rs is parent; for src/foo.rs it is parent/foo
        if p.name in ("mod.rs", "lib.rs", "main.rs"):
            base_dir = p.parent
        else:
            base_dir = p.parent / p.stem
        for m in pat.finditer(src):
            mname = m.group(1)
            cand1 = (base_dir / f"{mname}.rs").as_posix()
            cand2 = (base_dir / mname / "mod.rs").as_posix()
            prefix = (base_dir / mname).as_posix() + "/"
            if cand1 in rs_set:
                cfg_files.add(cand1)
            if cand2 in rs_set:
                cfg_files.add(cand2)
            for other in rs_paths:
                if other.startswith(prefix):
                    cfg_files.add(other)
    return cfg_files


def parse_rust_file(rel_path: str, source: str, file_is_cfg_test: bool = False) -> Dict[str, Any]:
    """Parse a single .rs file into skeleton hashes and function records."""
    tokens = tokenize_rust(source)
    base_mod, is_integration_test = _file_to_base_mod(rel_path)

    functions: List[Dict[str, Any]] = []
    # Ranges of token indices to replace in skeleton hashes: (start_tok, end_tok, placeholder, in_cfg_test)
    body_spans: List[Tuple[int, int, str, bool]] = []
    # Ranges of #[cfg(test)] mod blocks: (start_tok, end_tok)
    cfg_test_spans: List[Tuple[int, int]] = []

    def walk(start: int, end: int, mod_stack: List[str], in_cfg_test: bool,
             impl_type: Optional[str], trait_name: Optional[str], impl_generic: bool) -> None:
        i = start
        pending_attrs: List[List[Token]] = []
        attr_start_idx: Optional[int] = None
        while i < end:
            tok = tokens[i]
            # Inner attribute #![...] or outer attribute #[...]
            if tok.val == "#" and i + 1 < end and tokens[i + 1].val == "!":
                if i + 2 < end and tokens[i + 2].val == "[":
                    i = _find_matching(tokens, i + 2, "[", "]") + 1
                    continue
            if tok.val == "#" and i + 1 < end and tokens[i + 1].val == "[":
                if attr_start_idx is None:
                    attr_start_idx = i
                close = _find_matching(tokens, i + 1, "[", "]")
                pending_attrs.append(tokens[i:close + 1])
                i = close + 1
                continue

            # Visibility / qualifiers before item keyword
            item_start = attr_start_idx if attr_start_idx is not None else i
            is_pub = False
            is_unsafe = False
            is_const = False
            is_async = False
            is_extern = False
            j = i
            while j < end:
                v = tokens[j].val
                if v == "pub":
                    is_pub = True
                    j += 1
                    if j < end and tokens[j].val == "(":
                        j = _find_matching(tokens, j, "(", ")") + 1
                elif v == "unsafe":
                    is_unsafe = True
                    j += 1
                elif v == "const":
                    is_const = True
                    j += 1
                elif v == "async":
                    is_async = True
                    j += 1
                elif v == "extern":
                    is_extern = True
                    j += 1
                    if j < end and tokens[j].kind == "STR":
                        j += 1
                elif v == "default":
                    j += 1
                else:
                    break

            if j >= end:
                break

            kw = tokens[j].val
            is_test_attr, is_cfg_test_attr, attr_unjudgeable = _parse_attrs_text(pending_attrs)

            # mod name { ... }
            if kw == "mod" and j + 1 < end and tokens[j + 1].kind == "IDENT":
                mod_name = tokens[j + 1].val
                k = j + 2
                if k < end and tokens[k].val == "{":
                    close = _find_matching(tokens, k, "{", "}")
                    child_cfg_test = in_cfg_test or is_cfg_test_attr
                    if is_cfg_test_attr and not in_cfg_test:
                        cfg_test_spans.append((item_start, close))
                    walk(k + 1, close, mod_stack + [mod_name], child_cfg_test, None, None, False)
                    i = close + 1
                else:
                    # mod foo;
                    while k < end and tokens[k].val != ";":
                        k += 1
                    i = k + 1
                pending_attrs = []
                attr_start_idx = None
                continue

            # impl ... { ... }
            if kw == "impl":
                # Find opening brace of impl block
                k = j + 1
                angle_depth = 0
                has_generic = False
                for_idx = -1
                while k < end and not (tokens[k].val == "{" and angle_depth == 0):
                    if tokens[k].val == "<":
                        angle_depth += 1
                        has_generic = True
                    elif tokens[k].val == ">":
                        angle_depth = max(0, angle_depth - 1)
                    elif tokens[k].val == "for" and angle_depth == 0:
                        for_idx = k
                    k += 1
                if k < end and tokens[k].val == "{":
                    close = _find_matching(tokens, k, "{", "}")
                    header = tokens[j + 1:k]
                    t_name: Optional[str] = None
                    i_type: Optional[str] = None
                    if for_idx != -1:
                        # Trait impl: impl<...> Trait for Type
                        # Extract last IDENT before 'for' (skipping generics)
                        before_for = tokens[j + 1:for_idx]
                        after_for = tokens[for_idx + 1:k]
                        # Strip generic args to get trait name
                        t_idents = []
                        ad = 0
                        for bt in before_for:
                            if bt.val == "<": ad += 1
                            elif bt.val == ">": ad = max(0, ad - 1)
                            elif ad == 0 and bt.kind == "IDENT":
                                t_idents.append(bt.val)
                        t_name = t_idents[-1] if t_idents else "UnknownTrait"
                        for at in after_for:
                            if at.kind == "IDENT" and at.val not in ("where", "dyn", "impl"):
                                i_type = at.val
                                break
                    else:
                        ad = 0
                        idents = []
                        for ht in header:
                            if ht.val == "where": break
                            if ht.val == "<": ad += 1
                            elif ht.val == ">": ad = max(0, ad - 1)
                            elif ad == 0 and ht.kind == "IDENT":
                                idents.append(ht.val)
                        i_type = idents[-1] if idents else None
                    walk(k + 1, close, mod_stack, in_cfg_test or is_cfg_test_attr, i_type, t_name, has_generic)
                    i = close + 1
                else:
                    i = k + 1
                pending_attrs = []
                attr_start_idx = None
                continue

            # fn name(...) { ... }
            if kw == "fn" and j + 1 < end and tokens[j + 1].kind == "IDENT":
                fn_name = tokens[j + 1].val
                k = j + 2
                fn_generic = impl_generic
                # Scan signature to '{' or ';'
                paren_depth = 0
                while k < end:
                    v = tokens[k].val
                    if v == "(":
                        paren_depth += 1
                    elif v == ")":
                        paren_depth = max(0, paren_depth - 1)
                    elif v == "<" and paren_depth == 0:
                        fn_generic = True
                    elif v == "{" and paren_depth == 0:
                        break
                    elif v == ";" and paren_depth == 0:
                        break
                    k += 1
                if k < end and tokens[k].val == "{":
                    close = _find_matching(tokens, k, "{", "}")
                    body_toks = tokens[k + 1:close]
                    sig_toks = tokens[item_start:k]
                    calls, methods, body_risks = _extract_body_calls_and_risks(body_toks)
                    risks: List[str] = list(body_risks)
                    if is_unsafe:
                        risks.append("unsafe_fn")
                    if is_const:
                        risks.append("const_fn")
                    if is_extern:
                        risks.append("extern_fn")
                    if attr_unjudgeable:
                        risks.append("unjudgeable_attr")
                    if trait_name is not None:
                        if trait_name in IMPLICIT_TRAITS:
                            risks.append(f"implicit_trait:{trait_name}")
                        elif impl_generic or fn_generic:
                            risks.append(f"generic_trait_impl:{trait_name}")

                    full_mod_parts = ([base_mod] if base_mod else []) + mod_stack
                    mod_path = "::".join(full_mod_parts)
                    if impl_type:
                        qual = f"{mod_path}::{impl_type}::{fn_name}" if mod_path else f"{impl_type}::{fn_name}"
                    else:
                        qual = f"{mod_path}::{fn_name}" if mod_path else fn_name
                    fn_id = f"{rel_path}::{qual}:{tokens[j].line}"
                    test_name = None
                    if is_test_attr:
                        if is_integration_test:
                            test_name = f"integration:{Path(rel_path).stem}::{fn_name}"
                        else:
                            test_name = f"{mod_path}::{fn_name}" if mod_path else fn_name

                    body_hash = sha256_str(" ".join(t.val for t in body_toks))
                    sig_hash = sha256_str(" ".join(t.val for t in sig_toks))
                    is_judgeable = len(risks) == 0

                    functions.append({
                        "id": fn_id,
                        "file": rel_path,
                        "short_name": fn_name,
                        "qualified_name": qual,
                        "module_path": mod_path,
                        "impl_type": impl_type,
                        "trait_name": trait_name,
                        "start_line": tokens[j].line,
                        "end_line": tokens[close].line,
                        "is_test": is_test_attr,
                        "test_name": test_name,
                        "in_cfg_test": in_cfg_test or is_cfg_test_attr or is_integration_test,
                        "is_pub": is_pub or (impl_type is not None) or (trait_name is not None),
                        "is_generic": fn_generic,
                        "unjudgeable_reasons": sorted(set(risks)),
                        "body_hash": body_hash,
                        "sig_hash": sig_hash,
                        "calls": calls,
                        "methods": methods,
                    })

                    # Only replace judgeable function bodies in skeleton hash!
                    # Unjudgeable function bodies remain inside skeleton hash -> automatic fallback on edit.
                    if is_judgeable:
                        body_spans.append((k, close, f"<FN_BODY:{qual}>", in_cfg_test or is_cfg_test_attr))

                    i = close + 1
                else:
                    i = k + 1
                pending_attrs = []
                attr_start_idx = None
                continue

            # Skip other items (struct, enum, trait, use, const, static, type, macro_rules!, extern, ...)
            # Advance past balanced block or to ';'
            k = j
            while k < end:
                v = tokens[k].val
                if v == ";":
                    k += 1
                    break
                if v == "{":
                    k = _find_matching(tokens, k, "{", "}") + 1
                    break
                if v == "(":
                    k = _find_matching(tokens, k, "(", ")") + 1
                    continue
                if v == "[":
                    k = _find_matching(tokens, k, "[", "]") + 1
                    continue
                k += 1
            i = max(k, j + 1)
            pending_attrs = []
            attr_start_idx = None

    if file_is_cfg_test:
        cfg_test_spans.append((0, max(0, len(tokens) - 1)))
    walk(0, len(tokens), [], file_is_cfg_test, None, None, False)

    # Compute non_test_skeleton_hash: tokens outside cfg(test) blocks and outside judgeable fn bodies.
    # Anything in non-test code outside a judgeable fn body (imports, structs, enums, consts,
    # signatures, macros, unsafe fns, etc.) is hashed here.
    skip_map: Dict[int, Tuple[int, str]] = {}
    for s, e, ph, _ in body_spans:
        skip_map[s] = (e, ph)
    cfg_ranges = sorted(cfg_test_spans)

    def _in_cfg(idx: int) -> bool:
        for s, e in cfg_ranges:
            if s <= idx <= e:
                return True
        return False

    non_test_skel_parts: List[str] = []
    cfg_test_skel_parts: List[str] = []
    i = 0
    n = len(tokens)
    while i < n:
        if i in skip_map:
            end_i, ph = skip_map[i]
            if _in_cfg(i):
                cfg_test_skel_parts.append(ph)
            else:
                non_test_skel_parts.append(ph)
            i = end_i + 1
            continue
        if _in_cfg(i):
            cfg_test_skel_parts.append(tokens[i].val)
        else:
            non_test_skel_parts.append(tokens[i].val)
        i += 1

    return {
        "file": rel_path,
        "file_is_cfg_test": file_is_cfg_test,
        "file_hash": sha256_str(source),
        "non_test_skeleton_hash": sha256_str(" ".join(non_test_skel_parts)),
        "cfg_test_skeleton_hash": sha256_str(" ".join(cfg_test_skel_parts)),
        "functions": functions,
    }


# ---------------------------------------------------------------------------
# Static Call Graph + Real cargo-llvm-cov Coverage Refinement
# ---------------------------------------------------------------------------

def build_call_graph(files_data: Dict[str, Dict[str, Any]], coverage_data: Dict[str, Any]) -> Dict[str, Any]:
    """Build reverse call graph (callee -> reachable tests) refined by cargo-llvm-cov coverage."""
    all_funcs: Dict[str, Dict[str, Any]] = {}
    by_short: Dict[str, List[str]] = {}
    by_mod_short: Dict[Tuple[str, str], List[str]] = {}
    by_file_tests: Dict[str, List[str]] = {}
    test_id_to_name: Dict[str, str] = {}

    for rel, fdata in files_data.items():
        for fn in fdata["functions"]:
            fid = fn["id"]
            all_funcs[fid] = fn
            by_short.setdefault(fn["short_name"], []).append(fid)
            by_mod_short.setdefault((fn["module_path"], fn["short_name"]), []).append(fid)
            if fn["is_test"] and fn["test_name"]:
                test_id_to_name[fid] = fn["test_name"]
                by_file_tests.setdefault(rel, []).append(fn["test_name"])

    # Build reverse adjacency: callee_id -> set(caller_id)
    rev_edges: Dict[str, Set[str]] = {fid: set() for fid in all_funcs}

    for caller_id, caller in all_funcs.items():
        c_mod = caller["module_path"]
        c_file = caller["file"]
        # Direct/path calls and identifier references
        for call in caller["calls"]:
            short = call.rsplit("::", 1)[-1]
            cands = by_short.get(short)
            if not cands:
                continue
            for callee_id in cands:
                if callee_id == caller_id:
                    continue
                callee = all_funcs[callee_id]
                # Narrow strictly private module-local functions to same file or child module
                if not callee["is_pub"]:
                    if callee["file"] == c_file or c_mod.startswith(callee["module_path"] + "::") or callee["module_path"] == c_mod:
                        rev_edges[callee_id].add(caller_id)
                else:
                    # Public function or inherent/trait method:
                    # If callee is an inherent method on Type (e.g. Foo::new), require caller to
                    # reference Type (or be in impl Foo) when matching a non-method call.
                    c_type = callee["impl_type"]
                    if c_type is not None and callee["trait_name"] is None:
                        if caller["impl_type"] == c_type or c_type in caller["calls"] or f"{c_type}::{short}" in caller["calls"]:
                            rev_edges[callee_id].add(caller_id)
                    elif "::" in call:
                        if callee["qualified_name"].endswith(call) or callee["short_name"] == short:
                            rev_edges[callee_id].add(caller_id)
                    else:
                        rev_edges[callee_id].add(caller_id)
        # Method calls (.bar())
        for mname in caller["methods"]:
            cands = by_short.get(mname)
            if not cands:
                continue
            for callee_id in cands:
                if callee_id == caller_id:
                    continue
                callee = all_funcs[callee_id]
                if callee["impl_type"] is not None or callee["trait_name"] is not None:
                    rev_edges[callee_id].add(caller_id)

    # Map cargo-llvm-cov coverage (per target) onto function line intervals
    cov_targets_by_func: Dict[str, List[str]] = {}
    covered_funcs: Set[str] = set()
    for target_name, file_lines in coverage_data.get("targets", {}).items():
        for rel, executed_lines in file_lines.items():
            if rel not in files_data:
                continue
            line_set = set(executed_lines)
            for fn in files_data[rel]["functions"]:
                s, e = fn["start_line"], fn["end_line"]
                if any(s <= ln <= e for ln in line_set):
                    covered_funcs.add(fn["id"])
                    cov_targets_by_func.setdefault(fn["id"], []).append(target_name)

    # Store compact sparse reverse edges (callee_idx -> [caller_idx, ...]) using integer indices
    # so callgraph.json is small, builds in <1s, and queries run one BFS in milliseconds.
    func_ids = sorted(all_funcs.keys())
    id_to_idx = {fid: idx for idx, fid in enumerate(func_ids)}
    rev_adj: Dict[str, List[int]] = {}
    for fid, callers in rev_edges.items():
        if callers:
            rev_adj[str(id_to_idx[fid])] = sorted(id_to_idx[c] for c in callers)

    return {
        "schema_version": SCHEMA_VERSION,
        "total_functions": len(all_funcs),
        "total_tests": len(test_id_to_name),
        "covered_functions": len(covered_funcs),
        "covered_func_ids": sorted(covered_funcs),
        "func_ids": func_ids,
        "test_idx_to_name": {str(id_to_idx[fid]): tname for fid, tname in test_id_to_name.items()},
        "rev_adj": rev_adj,
        "cov_collected_targets": sorted(coverage_data.get("targets", {}).keys()),
        "cov_targets_by_func": {fid: sorted(set(ts)) for fid, ts in cov_targets_by_func.items()},
        "file_tests": {k: sorted(v) for k, v in by_file_tests.items()},
    }


def reachable_tests_for_func(cg: Dict[str, Any], fid: str) -> List[str]:
    """Run reverse BFS on static call graph, refined with real cargo-llvm-cov coverage."""
    func_ids: List[str] = cg.get("func_ids", [])
    test_idx_to_name: Dict[str, str] = cg.get("test_idx_to_name", {})
    rev_adj: Dict[str, List[int]] = cg.get("rev_adj", {})
    cov_targets: Dict[str, List[str]] = cg.get("cov_targets_by_func", {})
    collected: Set[str] = set(cg.get("cov_collected_targets", []))
    try:
        start_idx = func_ids.index(fid)
    except ValueError:
        return []

    static_reached: Set[str] = set()
    if str(start_idx) in test_idx_to_name:
        static_reached.add(test_idx_to_name[str(start_idx)])
    visited: Set[int] = {start_idx}
    q = deque([start_idx])
    while q:
        cur = q.popleft()
        for nxt in rev_adj.get(str(cur), ()):
            if nxt in visited:
                continue
            visited.add(nxt)
            tname = test_idx_to_name.get(str(nxt))
            if tname:
                static_reached.add(tname)
            q.append(nxt)

    # If this function is itself a test, return it directly
    if str(start_idx) in test_idx_to_name:
        return sorted(static_reached)

    exec_targets = set(cov_targets.get(fid, ()))
    if not collected or not exec_targets:
        # No coverage collected, or function was never executed during coverage (e.g. OS-specific):
        # fail closed to full static call graph.
        return sorted(static_reached)

    # Coverage-refined selection:
    # - Collected libmod:<mod> targets that executed fid keep their tests (static-reachable in <mod>,
    #   or all tests in <mod> if static missed a dynamic-dispatch edge).
    # - Collected libmod:<mod> targets that did NOT execute fid are pruned.
    # - Uncollected lib modules keep their static_reached tests (fail closed).
    # - Collected integration:<name> targets are kept iff they executed fid; uncollected keep static.
    collected_libmods = {t[7:] for t in collected if t.startswith("libmod:")}
    exec_libmods = {t[7:] for t in exec_targets if t.startswith("libmod:")}
    collected_ints = {t for t in collected if t.startswith("integration:")}
    exec_ints = {t for t in exec_targets if t.startswith("integration:")}

    all_tests_by_mod: Dict[str, List[str]] = {}
    for tname in test_idx_to_name.values():
        if not tname.startswith("integration:"):
            top = tname.split("::", 1)[0]
            all_tests_by_mod.setdefault(top, []).append(tname)

    refined: Set[str] = set()
    # 1. Lib tests
    static_by_mod: Dict[str, List[str]] = {}
    for tname in static_reached:
        if tname.startswith("integration:"):
            int_bin = "integration:" + tname.split(":", 1)[1].split("::", 1)[0]
            if int_bin not in collected_ints:
                refined.add(tname)
        else:
            top = tname.split("::", 1)[0]
            static_by_mod.setdefault(top, []).append(tname)

    for mod, tlist in static_by_mod.items():
        if mod not in collected_libmods:
            refined.update(tlist)
        elif mod in exec_libmods:
            refined.update(tlist)

    # Soundness for dynamic dispatch (Box<dyn Trait> / fn pointers):
    # if libmod:<mod> executed fid but static BFS found 0 tests in <mod>, include all tests in <mod>.
    for mod in exec_libmods:
        if mod not in static_by_mod:
            refined.update(all_tests_by_mod.get(mod, ()))

    # 2. Integration tests proven to execute fid
    for it in exec_ints:
        refined.add(it)

    return sorted(refined)


# ---------------------------------------------------------------------------
# Coverage Importer (from cargo-llvm-cov --json)
# ---------------------------------------------------------------------------

def extract_covered_lines_from_llvm_cov_json(json_path: Path, repo_root: Path) -> Dict[str, List[int]]:
    """Parse cargo-llvm-cov --json output -> {rel_path: sorted list of executed start lines}."""
    data = json.loads(json_path.read_text(encoding="utf-8"))
    root_str = str(repo_root.resolve()) + "/"
    by_file: Dict[str, Set[int]] = {}
    for entry in data.get("data", []):
        for fn in entry.get("functions", []):
            if fn.get("count", 0) <= 0:
                continue
            filenames = fn.get("filenames", [])
            if not filenames:
                continue
            fpath = filenames[0]
            if fpath.startswith(root_str):
                rel = fpath[len(root_str):]
            else:
                continue
            if not rel.startswith(("src/", "tests/")):
                continue
            regions = fn.get("regions", [])
            if regions:
                # Region format: [line_start, col_start, line_end, col_end, execution_count, ...]
                for reg in regions:
                    if len(reg) >= 5 and reg[4] > 0:
                        by_file.setdefault(rel, set()).add(int(reg[0]))
    return {k: sorted(v) for k, v in by_file.items()}


# ---------------------------------------------------------------------------
# Derived, Rebuildable, Hash-Verified Library (.anchor/library)
# ---------------------------------------------------------------------------

class FuncLibrary:
    def __init__(self, lib_dir: Path):
        self.lib_dir = Path(lib_dir)

    def _p(self, name: str) -> Path:
        return self.lib_dir / name

    def verify_integrity(self) -> Optional[str]:
        """Verify manifest and SHA-256 digests of every library file. Returns error or None."""
        mpath = self._p("manifest.json")
        if not mpath.exists():
            return "missing_manifest"
        try:
            manifest = json.loads(mpath.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as e:
            return f"corrupt_manifest:{e}"
        if manifest.get("schema_version") != SCHEMA_VERSION:
            return "schema_mismatch"
        body = {k: v for k, v in manifest.items() if k != "entry_digest"}
        if manifest.get("entry_digest") != sha256_str(canonical_json(body)):
            return "manifest_digest_mismatch"
        for fname, expected_hash in manifest.get("file_digests", {}).items():
            fp = self._p(fname)
            if not fp.exists():
                return f"missing_library_file:{fname}"
            actual = sha256_bytes(fp.read_bytes())
            if actual != expected_hash:
                return f"library_file_tampered:{fname}"
        return None

    def _write_verified(self, manifest_body: Dict[str, Any], payloads: Dict[str, Any]) -> None:
        self.lib_dir.mkdir(parents=True, exist_ok=True)
        digests: Dict[str, str] = {}
        for fname, obj in payloads.items():
            raw = canonical_json(obj).encode("utf-8")
            self._p(fname).write_bytes(raw)
            digests[fname] = sha256_bytes(raw)
        manifest_body["schema_version"] = SCHEMA_VERSION
        manifest_body["file_digests"] = digests
        manifest_body["entry_digest"] = sha256_str(canonical_json(manifest_body))
        self._p("manifest.json").write_text(json.dumps(manifest_body, indent=2, sort_keys=True), encoding="utf-8")

    def load_all(self) -> Tuple[Dict[str, Any], Dict[str, Any], Dict[str, Any], Dict[str, Any], Dict[str, Any]]:
        err = self.verify_integrity()
        if err:
            raise ValueError(f"Library integrity failed: {err}")
        return (
            json.loads(self._p("manifest.json").read_text(encoding="utf-8")),
            json.loads(self._p("functions.json").read_text(encoding="utf-8")),
            json.loads(self._p("callgraph.json").read_text(encoding="utf-8")),
            json.loads(self._p("coverage.json").read_text(encoding="utf-8")),
            json.loads(self._p("verdicts.json").read_text(encoding="utf-8")),
        )

    def build_or_update(
        self,
        repo_root: Path,
        coverage_targets: Optional[Dict[str, Dict[str, List[int]]]] = None,
        incremental: bool = True,
    ) -> Dict[str, Any]:
        """Build or incrementally update the library for repo_root. Returns timing/stats."""
        t0 = time.perf_counter()
        repo_root = Path(repo_root).resolve()

        old_files: Dict[str, Dict[str, Any]] = {}
        old_cov: Dict[str, Any] = {"targets": {}}
        old_verdicts: Dict[str, Any] = {"functions": {}}
        if incremental and self.verify_integrity() is None:
            _, old_f, _, old_cov, old_verdicts = self.load_all()
            old_files = old_f.get("files", {})

        if coverage_targets is not None:
            old_cov.setdefault("targets", {}).update(coverage_targets)

        # Scan all .rs files under src/ and tests/
        rs_paths: List[str] = []
        for top in ("src", "tests"):
            base = repo_root / top
            if not base.exists():
                continue
            for p in sorted(base.rglob("*.rs")):
                rel = p.relative_to(repo_root).as_posix()
                rs_paths.append(rel)

        # Hash global crate files too
        global_hashes: Dict[str, str] = {}
        for g in sorted(GLOBAL_CRATE_FILES):
            gp = repo_root / g
            if gp.exists():
                global_hashes[g] = sha256_bytes(gp.read_bytes())

        cfg_test_files = discover_cfg_test_files(repo_root, rs_paths)
        new_files: Dict[str, Dict[str, Any]] = {}
        reparsed = 0
        reused = 0
        for rel in rs_paths:
            raw = (repo_root / rel).read_text(encoding="utf-8", errors="replace")
            fhash = sha256_str(raw)
            is_ct = rel in cfg_test_files
            prev = old_files.get(rel)
            if prev is not None and prev.get("file_hash") == fhash and prev.get("file_is_cfg_test") == is_ct:
                new_files[rel] = prev
                reused += 1
            else:
                new_files[rel] = parse_rust_file(rel, raw, file_is_cfg_test=is_ct)
                reparsed += 1

        callgraph = build_call_graph(new_files, old_cov)
        functions_payload = {"schema_version": SCHEMA_VERSION, "files": new_files}
        manifest_body = {
            "global_hashes": global_hashes,
            "file_count": len(new_files),
            "function_count": callgraph["total_functions"],
            "test_count": callgraph["total_tests"],
            "covered_functions": callgraph["covered_functions"],
        }
        self._write_verified(manifest_body, {
            "functions.json": functions_payload,
            "callgraph.json": callgraph,
            "coverage.json": old_cov,
            "verdicts.json": old_verdicts,
        })
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        size_bytes = sum(p.stat().st_size for p in self.lib_dir.iterdir() if p.is_file())
        return {
            "elapsed_ms": round(elapsed_ms, 2),
            "files": len(new_files),
            "reparsed": reparsed,
            "reused": reused,
            "functions": callgraph["total_functions"],
            "tests": callgraph["total_tests"],
            "covered_functions": callgraph["covered_functions"],
            "size_bytes": size_bytes,
        }

    def record_all_pass(self, repo_root: Path, commit: str = "HEAD") -> int:
        """Record Pass verdicts for every function currently in the library."""
        manifest, funcs_doc, cg, cov, verdicts = self.load_all()
        vmap = verdicts.setdefault("functions", {})
        count = 0
        for fdata in funcs_doc["files"].values():
            for fn in fdata["functions"]:
                vmap[fn["id"]] = {
                    "body_hash": fn["body_hash"],
                    "sig_hash": fn["sig_hash"],
                    "verdict": "Pass",
                    "commit": commit,
                }
                count += 1
        manifest_body = {k: v for k, v in manifest.items() if k not in ("entry_digest", "file_digests")}
        self._write_verified(manifest_body, {
            "functions.json": funcs_doc,
            "callgraph.json": cg,
            "coverage.json": cov,
            "verdicts.json": verdicts,
        })
        return count


# ---------------------------------------------------------------------------
# Function-Level Selection Engine (Fail-Closed)
# ---------------------------------------------------------------------------

def select_affected_tests(repo_root: Path, lib_dir: Path) -> Dict[str, Any]:
    """Compare current repo_root against the verified library in lib_dir.

    Returns a dict:
      fallback_full_crate: bool
      fallback_reasons: [str]
      changed_files: [str]
      changed_functions: [str]
      selected_lib_tests: [str]      # cargo test --lib <filter>
      selected_integration_tests: [str]  # cargo test --test <name>
      always_run_lib_prefixes: [str]
      always_run_integration_tests: [str]
      total_lib_tests: int
      coverage_grounded: bool
    """
    repo_root = Path(repo_root).resolve()
    lib = FuncLibrary(lib_dir)

    err = lib.verify_integrity()
    if err:
        return {
            "fallback_full_crate": True,
            "fallback_reasons": [f"library_integrity:{err}"],
            "changed_files": [],
            "changed_functions": [],
            "selected_lib_tests": [],
            "selected_integration_tests": [],
            "always_run_lib_prefixes": list(ALWAYS_RUN_TEST_PREFIXES),
            "always_run_integration_tests": list(ALWAYS_RUN_INTEGRATION_TESTS),
            "total_lib_tests": 0,
            "coverage_grounded": False,
        }

    manifest, old_funcs_doc, old_cg, old_cov, verdicts = lib.load_all()
    old_files: Dict[str, Dict[str, Any]] = old_funcs_doc["files"]
    old_global_hashes: Dict[str, str] = manifest.get("global_hashes", {})
    covered_set: Set[str] = set(old_cg.get("covered_func_ids", []))

    fallback_reasons: List[str] = []

    # 1. Check global crate files (Cargo.toml, Cargo.lock, build.rs, ci.yml, rust-toolchain)
    for g in sorted(GLOBAL_CRATE_FILES):
        gp = repo_root / g
        cur_h = sha256_bytes(gp.read_bytes()) if gp.exists() else None
        old_h = old_global_hashes.get(g)
        if cur_h != old_h:
            fallback_reasons.append(f"global_file_changed:{g}")

    # 2. Check current .rs files under src/ and tests/
    cur_rs: Dict[str, str] = {}
    for top in ("src", "tests"):
        base = repo_root / top
        if not base.exists():
            continue
        for p in sorted(base.rglob("*.rs")):
            rel = p.relative_to(repo_root).as_posix()
            cur_rs[rel] = p.read_text(encoding="utf-8", errors="replace")

    cur_cfg_test_files = discover_cfg_test_files(repo_root, sorted(cur_rs.keys()))
    # Added or deleted .rs files -> fail closed unless it is a new #[cfg(test)]-only test file
    old_set = set(old_files.keys())
    cur_set = set(cur_rs.keys())
    new_cfg_test_files: List[str] = []
    for added in sorted(cur_set - old_set):
        if added in cur_cfg_test_files:
            new_cfg_test_files.append(added)
        else:
            fallback_reasons.append(f"new_rs_file:{added}")
    for removed in sorted(old_set - cur_set):
        fallback_reasons.append(f"deleted_rs_file:{removed}")

    changed_files: List[str] = []
    changed_functions: List[str] = []
    selected_lib_tests: Set[str] = set()
    selected_integration_tests: Set[str] = set()

    file_tests: Dict[str, List[str]] = old_cg.get("file_tests", {})

    if not fallback_reasons:
        for added in new_cfg_test_files:
            changed_files.append(added)
            nf = parse_rust_file(added, cur_rs[added], file_is_cfg_test=True)
            for fn in nf["functions"]:
                if fn["is_test"] and fn["test_name"]:
                    selected_lib_tests.add(fn["test_name"])
        for rel in sorted(cur_set & old_set):
            raw = cur_rs[rel]
            fhash = sha256_str(raw)
            old_fdata = old_files[rel]
            if fhash == old_fdata["file_hash"]:
                continue
            changed_files.append(rel)
            new_fdata = parse_rust_file(rel, raw, file_is_cfg_test=(rel in cur_cfg_test_files))

            # Check non-test skeleton hash!
            # Any edit outside a judgeable function body in non-test code -> fallback!
            if new_fdata["non_test_skeleton_hash"] != old_fdata["non_test_skeleton_hash"]:
                fallback_reasons.append(f"non_test_skeleton_changed:{rel}")
                continue

            # Compare functions by qualified_name (since line numbers may shift)
            old_by_q: Dict[str, List[Dict[str, Any]]] = {}
            for fn in old_fdata["functions"]:
                old_by_q.setdefault(fn["qualified_name"], []).append(fn)
            new_by_q: Dict[str, List[Dict[str, Any]]] = {}
            for fn in new_fdata["functions"]:
                new_by_q.setdefault(fn["qualified_name"], []).append(fn)

            # Check cfg(test) skeleton changes (e.g. new test or helper inside #[cfg(test)])
            if new_fdata["cfg_test_skeleton_hash"] != old_fdata["cfg_test_skeleton_hash"]:
                # If non-test skeleton is intact and only cfg(test) changed, run all tests in this file
                if rel.startswith("tests/"):
                    selected_integration_tests.add(Path(rel).stem)
                else:
                    for t in file_tests.get(rel, []):
                        selected_lib_tests.add(t)
                    for fn in new_fdata["functions"]:
                        if fn["is_test"] and fn["test_name"]:
                            selected_lib_tests.add(fn["test_name"])

            # Check each function in new file
            for qname, new_list in new_by_q.items():
                old_list = old_by_q.get(qname)
                if old_list is None or len(old_list) != len(new_list):
                    # Added or overloaded function
                    if all(fn["in_cfg_test"] for fn in new_list):
                        # Only inside #[cfg(test)]: run all tests in this file/module
                        if rel.startswith("tests/"):
                            selected_integration_tests.add(Path(rel).stem)
                        else:
                            for t in file_tests.get(rel, []):
                                selected_lib_tests.add(t)
                            for fn in new_fdata["functions"]:
                                if fn["is_test"] and fn["test_name"]:
                                    selected_lib_tests.add(fn["test_name"])
                    else:
                        fallback_reasons.append(f"fn_set_changed:{rel}:{qname}")
                    continue

                for old_fn, new_fn in zip(old_list, new_list):
                    if old_fn["sig_hash"] != new_fn["sig_hash"]:
                        if old_fn["in_cfg_test"] and new_fn["in_cfg_test"]:
                            if rel.startswith("tests/"):
                                selected_integration_tests.add(Path(rel).stem)
                            else:
                                for t in file_tests.get(rel, []):
                                    selected_lib_tests.add(t)
                                for fn in new_fdata["functions"]:
                                    if fn["is_test"] and fn["test_name"]:
                                        selected_lib_tests.add(fn["test_name"])
                        else:
                            fallback_reasons.append(f"sig_changed:{rel}:{qname}")
                        continue
                    if old_fn["body_hash"] == new_fn["body_hash"]:
                        continue
                    # Function body changed!
                    changed_functions.append(old_fn["id"])
                    if old_fn["unjudgeable_reasons"] or new_fn["unjudgeable_reasons"]:
                        reasons = sorted(set(old_fn["unjudgeable_reasons"] + new_fn["unjudgeable_reasons"]))
                        fallback_reasons.append(f"unjudgeable_fn:{qname}:{','.join(reasons)}")
                        continue
                    if new_fn["is_test"] and new_fn["test_name"]:
                        if new_fn["test_name"].startswith("integration:"):
                            selected_integration_tests.add(new_fn["test_name"].split(":", 1)[1].split("::", 1)[0])
                        else:
                            selected_lib_tests.add(new_fn["test_name"])
                        continue

                    reached = reachable_tests_for_func(old_cg, old_fn["id"])
                    if not reached:
                        # Soundness rule: if a changed non-test function has NO known reaching tests,
                        # fall back if it is pub or uncovered (we cannot prove no test depends on it).
                        if old_fn["is_pub"] or old_fn["id"] not in covered_set:
                            fallback_reasons.append(f"no_reaching_tests:{qname}")
                            continue
                    for tname in reached:
                        if tname.startswith("integration:"):
                            selected_integration_tests.add(tname.split(":", 1)[1].split("::", 1)[0])
                        else:
                            selected_lib_tests.add(tname)

    total_lib_tests = sum(
        1 for fdata in old_files.values() for fn in fdata["functions"]
        if fn["is_test"] and not (fn["test_name"] or "").startswith("integration:")
    )

    return {
        "fallback_full_crate": len(fallback_reasons) > 0,
        "fallback_reasons": fallback_reasons,
        "changed_files": changed_files,
        "changed_functions": changed_functions,
        "selected_lib_tests": sorted(selected_lib_tests),
        "selected_integration_tests": sorted(selected_integration_tests),
        "always_run_lib_prefixes": list(ALWAYS_RUN_TEST_PREFIXES),
        "always_run_integration_tests": list(ALWAYS_RUN_INTEGRATION_TESTS),
        "total_lib_tests": total_lib_tests,
        "coverage_grounded": len(old_cov.get("targets", {})) > 0,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="Heron Stage 2a function-level test selection library")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_b = sub.add_parser("build", help="Build or incrementally update .anchor/library")
    p_b.add_argument("--repo", default=".")
    p_b.add_argument("--lib-dir", default=".anchor/library")
    p_b.add_argument("--full", action="store_true", help="Rebuild from scratch (ignore incremental cache)")
    p_b.add_argument("--record-pass", action="store_true")

    p_covdir = sub.add_parser("import-cov-dir", help="Bulk import llvm-cov JSON files from a directory")
    p_covdir.add_argument("--repo", default=".")
    p_covdir.add_argument("--lib-dir", default=".anchor/library")
    p_covdir.add_argument("--dir", required=True, help="Directory with integration_*.json and libmod_*.json")

    p_c = sub.add_parser("import-cov", help="Import cargo-llvm-cov --json into .anchor/library")
    p_c.add_argument("--repo", default=".")
    p_c.add_argument("--lib-dir", default=".anchor/library")
    p_c.add_argument("--target", required=True, help="e.g. lib or integration:axiom")
    p_c.add_argument("--cov-json", required=True)

    p_s = sub.add_parser("select", help="Select affected tests for current repo edits")
    p_s.add_argument("--repo", default=".")
    p_s.add_argument("--lib-dir", default=".anchor/library")
    p_s.add_argument("--json", action="store_true")

    p_q = sub.add_parser("query", help="Query tests reaching a function name or file")
    p_q.add_argument("--lib-dir", default=".anchor/library")
    p_q.add_argument("--fn", required=True, help="Function name substring")

    args = ap.parse_args(argv)
    if args.cmd == "build":
        lib = FuncLibrary(Path(args.lib_dir))
        stats = lib.build_or_update(Path(args.repo), incremental=not args.full)
        if args.record_pass:
            stats["recorded_verdicts"] = lib.record_all_pass(Path(args.repo))
        print(json.dumps(stats, indent=2))
        return 0
    if args.cmd == "import-cov-dir":
        lib = FuncLibrary(Path(args.lib_dir))
        cov_dir = Path(args.dir)
        targets_map: Dict[str, Dict[str, List[int]]] = {}
        for jf in sorted(cov_dir.glob("*.json")):
            stem = jf.stem
            if stem.startswith("integration_"):
                tname = "integration:" + stem[len("integration_"):]
            elif stem.startswith("libmod_"):
                tname = "libmod:" + stem[len("libmod_"):]
            else:
                continue
            targets_map[tname] = extract_covered_lines_from_llvm_cov_json(jf, Path(args.repo))
        stats = lib.build_or_update(Path(args.repo), coverage_targets=targets_map, incremental=True)
        print(json.dumps({"imported_targets": len(targets_map), **stats}, indent=2))
        return 0
    if args.cmd == "import-cov":
        lib = FuncLibrary(Path(args.lib_dir))
        lines = extract_covered_lines_from_llvm_cov_json(Path(args.cov_json), Path(args.repo))
        stats = lib.build_or_update(Path(args.repo), coverage_targets={args.target: lines}, incremental=True)
        print(json.dumps({"target": args.target, "covered_files": len(lines), **stats}, indent=2))
        return 0
    if args.cmd == "select":
        res = select_affected_tests(Path(args.repo), Path(args.lib_dir))
        if args.json:
            print(json.dumps(res, indent=2))
        else:
            if res["fallback_full_crate"]:
                print(f"FALLBACK_FULL_CRATE reasons={res['fallback_reasons']}")
            else:
                print(f"SELECTED lib_tests={len(res['selected_lib_tests'])}/{res['total_lib_tests']} integration={res['selected_integration_tests']}")
        return 0
    if args.cmd == "query":
        lib = FuncLibrary(Path(args.lib_dir))
        _, funcs_doc, cg, _, _ = lib.load_all()
        hits = {}
        for fdata in funcs_doc["files"].values():
            for fn in fdata["functions"]:
                if args.fn in fn["qualified_name"] or args.fn == fn["short_name"]:
                    hits[fn["id"]] = reachable_tests_for_func(cg, fn["id"])
        print(json.dumps(hits, indent=2))
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
