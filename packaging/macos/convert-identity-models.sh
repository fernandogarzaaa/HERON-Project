#!/usr/bin/env bash
# Agent Link identity models (U10p): download the ONNX files pinned in
# docs/spikes/agent-link-identity.md, check their SHA-256, convert them to Core ML ML programs,
# check parity against onnxruntime (cosine >= 0.999 on 50 inputs each), compile them with
# `xcrun coremlcompiler`, and write packaging/macos/identity/{face,voice}.mlmodelc plus
# identity.sha256. build-app.sh copies the folder to Contents/Resources/identity/.
#
# Needs an Apple Silicon Mac with Xcode (CI's macos-15 runner, or the owner's Mac) and Python 3.12.
# Usage: bash packaging/macos/convert-identity-models.sh [--work DIR]
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
out="$here/identity"
work="${TMPDIR:-/tmp}/heron-identity"
while [ $# -gt 0 ]; do
  case "$1" in
    --work) work="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

FACE_URL="https://media.githubusercontent.com/media/opencv/opencv_zoo/ba91a3b91d00d76e86540d4013f944bd6b514e39/models/face_recognition_sface/face_recognition_sface_2021dec.onnx"
FACE_SHA256="0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79"
VOICE_URL="https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34/resolve/ff1ac5bca8ef11e90662b879aa923979e0bd277b/voxceleb_resnet34.onnx"
VOICE_SHA256="9fea6516d7ad6bf0a76c7689f5a49b65d330fad6dde96c91bb4435ffbfe056a1"
# Public speech for the fixed voice centering mean (CC BY 4.0). dev-clean, so the test-clean set
# the measurement protocol uses for impostor trials stays unseen.
SPEECH_URL="https://www.openslr.org/resources/12/dev-clean.tar.gz"
# Matches the SHA-256 in torchaudio 2.8.0 datasets/librispeech.py _CHECKSUMS (checked 2026-12-21).
SPEECH_SHA256="${HERON_SPEECH_SHA256:-76f87d090650617fca0cac8f88b9416e0ebf80350acb97b343a85fa903728ab3}"

if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
  echo "convert-identity-models.sh needs an Apple Silicon Mac (Core ML parity and coremlcompiler)." >&2
  exit 1
fi

mkdir -p "$work" "$out"
fetch() { # url sha256 file
  if [ ! -s "$3" ] || { [ -n "$2" ] && [ "$(shasum -a 256 "$3" | cut -d' ' -f1)" != "$2" ]; }; then
    curl --fail --location --retry 3 --silent --show-error -o "$3.part" "$1"
    mv "$3.part" "$3"
  fi
  got="$(shasum -a 256 "$3" | cut -d' ' -f1)"
  if [ -z "$2" ]; then
    echo "$3: SHA-256 $got (not pinned yet)"
  elif [ "$got" != "$2" ]; then
    echo "$3: SHA-256 $got, expected $2" >&2
    exit 1
  fi
}
fetch "$FACE_URL" "$FACE_SHA256" "$work/face.onnx"
fetch "$VOICE_URL" "$VOICE_SHA256" "$work/voice.onnx"
fetch "$SPEECH_URL" "$SPEECH_SHA256" "$work/dev-clean.tar.gz"

python3 -m venv "$work/venv"
"$work/venv/bin/pip" install --quiet --disable-pip-version-check -r "$here/identity/requirements.txt"

rm -rf "$work/out" && mkdir -p "$work/out"
reference="$repo/macos/HeronMac/Tests/HeronCoreTests/Fixtures/identity-reference.json"
mkdir -p "$(dirname "$reference")"
"$work/venv/bin/python" "$here/identity/convert.py" --face "$work/face.onnx" --voice "$work/voice.onnx" \
  --speech "$work/dev-clean.tar.gz" --out "$work/out" --reference-out "$reference"

for m in face voice; do
  rm -rf "$out/$m.mlmodelc"
  xcrun coremlcompiler compile "$work/out/$m.mlpackage" "$out" >/dev/null
  test -d "$out/$m.mlmodelc"
done
cp "$work/out/voice_mean.json" "$work/out/parity.json" "$out/"

# One line per compiled model: the SHA-256 over its files, sorted by path, then the input pins.
folder_sha() {
  (cd "$out/$1" && find . -type f ! -name '.DS_Store' | LC_ALL=C sort | while read -r f; do printf '%s  %s\n' "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$f"; done) | shasum -a 256 | cut -d' ' -f1
}
{
  echo "$(folder_sha face.mlmodelc)  face.mlmodelc"
  echo "$(folder_sha voice.mlmodelc)  voice.mlmodelc"
  echo "$(shasum -a 256 "$out/voice_mean.json" | cut -d' ' -f1)  voice_mean.json"
  echo "$(shasum -a 256 "$work/dev-clean.tar.gz" | cut -d' ' -f1)  speech/dev-clean.tar.gz"
  echo "$FACE_SHA256  onnx/face_recognition_sface_2021dec.onnx"
  echo "$VOICE_SHA256  onnx/voxceleb_resnet34.onnx"
} > "$out/identity.sha256"
cat "$out/identity.sha256"
"$here/check-identity-models.sh"
cat "$out/parity.json"
