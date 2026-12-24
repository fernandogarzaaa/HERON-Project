#!/usr/bin/env python3
"""Write the license texts of the Rust libraries built into Heron, which their licenses ask to go
with the program. Run from the repository root, with the libraries already downloaded (cargo build):

    python3 packaging/rust-licenses.py OUTPUT.txt [TARGET ...]

Each text is printed once, under the libraries it belongs to.
"""
import json
import pathlib
import subprocess
import sys

NAMES = ("license", "licence", "copying", "copyright", "notice", "unlicense")


def libraries(targets):
    command = ["cargo", "metadata", "--format-version", "1", "--locked", "--all-features"]
    for target in targets:
        command += ["--filter-platform", target]
    data = json.loads(subprocess.run(command, check=True, stdout=subprocess.PIPE).stdout)
    packages = {p["id"]: p for p in data["packages"]}
    nodes = {n["id"]: n for n in data["resolve"]["nodes"]}
    # Only what ends up in the program: not what the tests and build scripts use.
    seen, todo = set(), [data["resolve"]["root"]]
    while todo:
        here = todo.pop()
        if here in seen:
            continue
        seen.add(here)
        todo += [d["pkg"] for d in nodes[here]["deps"] if any(k["kind"] is None for k in d["dep_kinds"])]
    seen.discard(data["resolve"]["root"])
    return sorted((packages[i] for i in seen), key=lambda p: (p["name"], p["version"]))


def texts(package):
    folder = pathlib.Path(package["manifest_path"]).parent
    files = {f for f in folder.iterdir() if f.is_file() and f.name.lower().startswith(NAMES)}
    if package["license_file"]:
        files.add(folder / package["license_file"])
    for file in sorted(files):
        text = file.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n").strip()
        if text:
            yield text


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    by_text, without = {}, []
    found = libraries(sys.argv[2:])
    for package in found:
        name = f"{package['name']} {package['version']}"
        mine = list(texts(package))
        for text in mine:
            by_text.setdefault(text, []).append(name)
        if not mine:
            without.append(f"{name}: {package['license'] or 'no license named'}, {package['repository'] or 'https://crates.io/crates/' + package['name']}")
    if len(found) < 50:
        sys.exit(f"only {len(found)} libraries found; expected hundreds")
    out = ["The Rust libraries built into Heron, and their licenses."]
    if without:
        out.append("These name their license but carry no text of it:\n\n" + "\n".join(without))
    out += [", ".join(names) + "\n\n" + text for text, names in sorted(by_text.items(), key=lambda i: i[1])]
    pathlib.Path(sys.argv[1]).write_text(("\n\n" + "=" * 80 + "\n\n").join(out) + "\n", encoding="utf-8", newline="\n")
    print(f"Wrote the licenses of {len(found)} Rust libraries to {sys.argv[1]}")


if __name__ == "__main__":
    main()
