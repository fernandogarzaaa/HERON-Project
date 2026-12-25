#!/usr/bin/env bash
# Makes the update feed for a release, and publishes it (.github/workflows/release.yml).
#
#   SIGNATURE=... PUBLIC_KEY=... packaging/macos/sparkle-feed.sh write v0.4.2 ARCHIVE.zip appcast.xml
#   packaging/macos/sparkle-feed.sh push v0.4.2 appcast.xml
#
# `write` checks the signature with the key inside the app, as installed copies will, and puts the release at
# the top of the feed that is on the appcast branch now. `push` commits the file there. The branch holds only
# appcast.xml, and each release adds one commit. Both can be run again.
set -euo pipefail
REPO=${GITHUB_REPOSITORY:-fernandogarzaaa/HERON-Project}
here=$(cd "$(dirname "$0")" && pwd)

# Fetches the appcast branch into FETCH_HEAD. Answers 1 if there is none yet, and stops if GitHub can't be reached.
fetch_feed() {
  local found=0
  git ls-remote --exit-code --heads origin refs/heads/appcast >/dev/null || found=$?
  case $found in
    0) git fetch --quiet --depth=1 origin refs/heads/appcast || exit 1 ;;
    2) return 1 ;;
    *) echo "The appcast branch could not be read" >&2; exit 1 ;;
  esac
}

case "${1:-}" in
  write)
    [ "$#" -eq 4 ] || { echo "usage: sparkle-feed.sh write TAG ARCHIVE OUT" >&2; exit 2; }
    tag=$2 archive=$3 out=$4
    bash "$here/sparkle-verify.sh" "$archive" "${SIGNATURE:?}" "${PUBLIC_KEY:?}"
    existing=$(mktemp)
    trap 'rm -f "$existing"' EXIT
    if fetch_feed; then git show FETCH_HEAD:appcast.xml > "$existing"; fi
    python3 "$here/sparkle-appcast.py" \
      --existing "$existing" \
      --out "$out" \
      --version "${tag#v}" \
      --url "https://github.com/$REPO/releases/download/$tag/Heron-macos-universal.zip" \
      --length "$(wc -c < "$archive" | tr -d ' ')" \
      --signature "$SIGNATURE" \
      --changelog "$here/../../CHANGELOG.md" \
      --link "https://github.com/$REPO/releases/tag/$tag"
    ;;
  push)
    [ "$#" -eq 3 ] || { echo "usage: sparkle-feed.sh push TAG APPCAST" >&2; exit 2; }
    tag=$2 file=$3
    [ -s "$file" ] || { echo "$file is missing or empty" >&2; exit 1; }
    parent=()
    if fetch_feed; then parent=(-p "$(git rev-parse FETCH_HEAD)"); fi
    blob=$(git hash-object -w "$file")
    tree=$(printf '100644 blob %s\tappcast.xml\n' "$blob" | git mktree)
    # [skip ci]: no workflow runs on this branch anyway, but a push there should never start one.
    commit=$(git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
      commit-tree "$tree" ${parent[@]+"${parent[@]}"} -m "appcast: Heron $tag [skip ci]")
    git push origin "$commit:refs/heads/appcast"
    echo "Feed: https://raw.githubusercontent.com/$REPO/appcast/appcast.xml"
    ;;
  *) echo "usage: sparkle-feed.sh write|push ..." >&2; exit 2 ;;
esac
