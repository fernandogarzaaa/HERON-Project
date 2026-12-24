#!/usr/bin/env bash
# Builds dist/Heron-linux-x64.tar.gz: the heron command-line tool.
# Needs libssl-dev and pkg-config. Run from the repository root:
#   ./packaging/linux/build.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
cargo build --release --bins
OUT=dist/Heron-linux-x64
rm -rf "$OUT" dist/Heron-linux-x64.tar.gz
mkdir -p "$OUT"
cp target/release/heron "$OUT/"
cp packaging/icons/256x256.png "$OUT/heron.png"
cp packaging/linux/install.sh "$OUT/install.sh"
cp LICENSE LICENSE-APACHE THIRD_PARTY_NOTICES.md "$OUT/"
python3 packaging/rust-licenses.py "$OUT/RUST-LICENSES.txt" x86_64-unknown-linux-gnu
chmod +x "$OUT/install.sh"
tar -C dist -czf dist/Heron-linux-x64.tar.gz Heron-linux-x64
echo "Built dist/Heron-linux-x64.tar.gz"
