#!/usr/bin/env bash
# Puts shared/HeronLake/Lake/lake.json into a Swift file, because the Mac app can carry no resource bundles.
# Run it after every change to lake.json. A test in src/server/office.rs notices when it was forgotten.
set -euo pipefail
cd "$(dirname "$0")/../shared/HeronLake"
out=Sources/HeronLake/LakeFile.swift
{
  echo '// Made by scripts/embed-lake.sh from Lake/lake.json. Change that file, not this one.'
  echo 'enum LakeFile {'
  printf '    static let pictures = ###"""\n'
  cat Lake/lake.json
  printf '"""###\n}\n'
} > "$out"
echo "Wrote $out"
