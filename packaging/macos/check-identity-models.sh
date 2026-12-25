#!/usr/bin/env bash
# Compares the committed face and voice models with packaging/macos/identity/identity.sha256, which
# convert-identity-models.sh writes. A folder's hash is the SHA-256 over its files, sorted by path.
set -euo pipefail
cd "$(dirname "$0")/identity"

sha() { shasum -a 256 "$@" | cut -d' ' -f1; }
folder_sha() {
  (cd "$1" && find . -type f ! -name '.DS_Store' | LC_ALL=C sort \
    | while read -r f; do printf '%s  %s\n' "$(sha "$f")" "$f"; done) | sha
}
check() {
  local pinned
  pinned=$(awk -v f="$1" '$2 == f { print $1 }' identity.sha256)
  [ -n "$pinned" ] && [ "$pinned" = "$2" ] || { echo "packaging/macos/identity/$1 is not the one identity.sha256 names" >&2; exit 1; }
}
check face.mlmodelc "$(folder_sha face.mlmodelc)"
check voice.mlmodelc "$(folder_sha voice.mlmodelc)"
check voice_mean.json "$(sha voice_mean.json)"
echo "The identity models match identity.sha256."
