#!/usr/bin/env bash
# Runs the meeting server's setup script against a small stand-in for Attendee, with pretend docker and
# curl commands. Nothing is downloaded, built or started.
set -euo pipefail
cd "$(dirname "$0")/.."
bash -n packaging/meeting-server/setup.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; cat "$tmp/out" >&2 2>/dev/null || true; exit 1; }

# The stand-in has the lines the script takes out.
repo="$tmp/repo"
mkdir -p "$repo/bots/web_bot_adapter"
printf '%s\n' a --disable-blink-features=AutomationControlled '"excludeSwitches", ["enable-automation"]' b > "$repo/bots/web_bot_adapter/web_bot_adapter.py"
printf '%s\n' FROM 'COPY bots/web_bot_adapter/patch_chromedriver.py /tmp/' 'RUN python3 /tmp/patch_chromedriver.py x \' '  && true \' '  && rm /tmp/patch_chromedriver.py' END > "$repo/Dockerfile"
echo Attendee > "$repo/README.md"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=t -c user.email=t@example.com commit -qm one
commit=$(git -C "$repo" rev-parse HEAD)

mkdir "$tmp/bin" "$tmp/script"
cat > "$tmp/bin/docker" <<'SH'
#!/usr/bin/env bash
case " $* " in *" exec "*) cat >/dev/null; echo "RESULT 0123456789012345678901234567890123456789" ;; esac
SH
cat > "$tmp/bin/curl" <<'SH'
#!/usr/bin/env bash
case "$*" in *"127.0.0.1:$LISTENING/"*) exit 0 ;; *) exit 7 ;; esac
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/sleep"
chmod +x "$tmp/bin/"*
sed "s/^ATTENDEE_COMMIT=.*/ATTENDEE_COMMIT=\"$commit\"/" packaging/meeting-server/setup.sh > "$tmp/script/setup.sh"
grep -q "$commit" "$tmp/script/setup.sh" || fail "the stand-in is not used"

unset HERON_MEETING_SERVER_PORT HERON_MEETING_SERVER_DIR
export PATH="$tmp/bin:$PATH" ATTENDEE_REPO="$repo" LISTENING=8000
setup() { bash "$tmp/script/setup.sh" "$@" > "$tmp/out" 2>&1; }

# Somebody's own folder is left alone, also one without a README.
export HERON_MEETING_SERVER_DIR="$tmp/own"
mkdir -p "$tmp/own/attendee"
echo mine > "$tmp/own/attendee/notes.txt"
setup && fail "it took over a folder that is not its own"
[ "$(cat "$tmp/own/attendee/notes.txt")" = mine ] || fail "it erased somebody's folder"
[ "$(ls -A "$tmp/own")" = attendee ] || fail "it left files beside somebody's folder"
echo "This was modified by me." > "$tmp/own/attendee/MODIFIED.md"
setup && fail "it took another note for its own"
[ -e "$tmp/own/attendee/notes.txt" ] || fail "it erased somebody's changed copy"

export HERON_MEETING_SERVER_DIR="$tmp/compose"
mkdir "$tmp/compose"
echo "services: {}" > "$tmp/compose/compose.yaml"
setup && fail "it took over another compose.yaml"
echo yes | setup remove && fail "it removed another server"
[ "$(cat "$tmp/compose/compose.yaml")" = "services: {}" ] || fail "it replaced somebody's compose.yaml"

# A download that fails leaves nothing in the way of the next try.
export HERON_MEETING_SERVER_DIR="$tmp/server"
ATTENDEE_REPO="$tmp/nowhere" setup && fail "it went on without a download"
[ -z "$(ls -A "$tmp/server")" ] || fail "a failed download left files behind"

HERON_MEETING_SERVER_PORT=8017 LISTENING=8017 setup || fail "the first setup"
grep -q AutomationControlled "$tmp/server/attendee/bots/web_bot_adapter/web_bot_adapter.py" && fail "the browser still hides itself"
rm "$tmp/script/connect.json"

# The port that was chosen stays, in a shell that does not name it.
export LISTENING=8017
setup start || fail "start forgot the port"
grep -q 'http://localhost:8017' "$tmp/out" || fail "start names another port"
setup key || fail "a new key"
grep -q '"http://localhost:8017"' "$tmp/script/connect.json" || fail "the connection file names another port"
setup || fail "running it again"
grep -q '127.0.0.1:8017:8000' "$tmp/server/compose.yaml" || fail "an update changed the port"
[ "$(grep -c 'Modified by Heron' "$tmp/server/attendee/Dockerfile")" = 1 ] || fail "an update changed the copy twice"

# An update that cannot download keeps the copy that works.
git -C "$tmp/server/attendee" -c user.name=t -c user.email=t@example.com commit -qam older
ATTENDEE_REPO="$tmp/nowhere" setup && fail "it went on without the new version"
[ -f "$tmp/server/attendee/Dockerfile" ] || fail "a failed update erased the working copy"
setup || fail "the update"
[ "$(git -C "$tmp/server/attendee" rev-parse HEAD)" = "$commit" ] || fail "the update kept the old version"

echo yes | setup remove || fail "remove"
[ -z "$(ls -A "$tmp/server")" ] || fail "remove left files behind"
echo "Meeting server setup test: OK"
