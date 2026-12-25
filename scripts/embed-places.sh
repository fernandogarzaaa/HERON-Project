#!/usr/bin/env bash
# Puts shared/HeronPlaces/Places/places.json into a Swift file, because the Mac app can carry no resource bundles.
# Run it after every change to places.json. A test in src/places.rs notices when it was forgotten.
set -euo pipefail
cd "$(dirname "$0")/../shared/HeronPlaces"
out=Sources/HeronPlaces/PlaceFile.swift
{
  echo '// Made by scripts/embed-places.sh from Places/places.json. Change that file, not this one.'
  echo 'enum PlaceFile {'
  printf '    static let json = ###"""\n'
  cat Places/places.json
  printf '\n"""###\n}\n'
} > "$out"
echo "Wrote $out"
