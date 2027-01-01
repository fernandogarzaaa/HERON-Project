#!/usr/bin/env bash
# Puts shared/HeronAvatar/Characters into a Swift file, because the Mac app can carry no resource bundles.
# Run it after every change to characters.js, room.js or pictures.json. A test in src/looks.rs notices when it was forgotten.
set -euo pipefail
cd "$(dirname "$0")/../shared/HeronAvatar"
out=Sources/HeronAvatar/CharacterFiles.swift
{
  echo '// Made by scripts/embed-characters.sh from Characters/. Change those files, not this one.'
  echo 'enum CharacterFiles {'
  printf '    static let script = ###"""\n'
  cat Characters/characters.js
  printf '"""###\n\n    static let room = ###"""\n'
  cat Characters/room.js
  printf '"""###\n\n    static let pictures = ###"""\n'
  cat Characters/pictures.json
  printf '"""###\n}\n'
} > "$out"
echo "Wrote $out"
