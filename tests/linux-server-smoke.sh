#!/usr/bin/env bash
# Installs Heron as a server on THIS machine, checks it, and removes it. For a throwaway machine with
# systemd (a CI runner) only: it makes an account, a service and folders under /etc and /var.
#   sudo tests/linux-server-smoke.sh target/debug/heron
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
[ ! -e /var/lib/heron ] && [ ! -e /etc/heron ] || { echo "Heron is already on this machine; not touching it"; exit 1; }
binary="$(realpath "$1")"
cd "$(dirname "$0")/.."
bash -n packaging/server/setup.sh
fail() { echo "FAIL: $*" >&2; journalctl -u heron -n 40 --no-pager >&2 || true; exit 1; }

tmp=$(mktemp -d)
mkdir "$tmp/Heron-linux-x64"
cp "$binary" "$tmp/Heron-linux-x64/heron"
tar -C "$tmp" -czf "$tmp/heron.tar.gz" Heron-linux-x64
setup=packaging/server/setup.sh

"$setup" "$tmp/heron.tar.gz" | tee "$tmp/first"
link=$(grep -o 'http://127.0.0.1:[0-9]*/?token=[0-9a-f]*' "$tmp/first" | head -1)
token=${link#*token=}
origin=${link%%/\?*}
ask() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

[ "$(ask -H "x-heron-token: $token" "$origin/api/settings")" = 200 ] || fail "the link does not open"
[ "$(ask "$origin/api/settings")" = 401 ] || fail "it answers without the token"
[ "$(ask -H "x-heron-token: $token" -H 'Host: heron.example.com' "$origin/api/settings")" = 403 ] || fail "it answers to another name"
ss -ltnH "sport = :${origin##*:}" | awk '{print $4}' | grep -qv '^127\.0\.0\.1:' && fail "it listens beyond this machine"
journalctl -u heron --no-pager | grep -q "$token" && fail "the token is in the log"

# A key saved in the app is encrypted, and nothing is readable by other accounts.
curl -sf -X POST -H "x-heron-token: $token" -H 'content-type: application/json' -d '{"api_key":"sk-smoke-test-secret"}' "$origin/api/settings" >/dev/null || fail "saving a key"
[ -s /var/lib/heron/.heron/vault.json ] || fail "the key is not in the vault"
grep -rqs "sk-smoke-test-secret" /var/lib/heron /etc/heron && fail "a saved key is readable on the disk"
runuser -u nobody -- cat /etc/heron/vault.key 2>/dev/null && fail "another account reads the vault key"
[ ! -e /var/lib/heron/.heron/db.key ] || fail "the database key is beside the database"

# What a command of an agent sees, run the way Heron runs one, beside the running Heron.
pid=$(systemctl show -p MainPID --value heron)
seen=$(runuser -u heron -- /usr/bin/bwrap --die-with-parent --ro-bind / / --dev-bind /dev /dev --tmpfs /tmp --unshare-user --unshare-pid --proc /proc --cap-drop ALL --bind /var/lib/heron/work /var/lib/heron/work \
  --tmpfs /var/lib/heron/.heron --tmpfs /etc/heron --chdir /var/lib/heron/work -- \
  sh -c "cat /etc/heron/vault.key /proc/$pid/root/etc/heron/vault.key /proc/$pid/root/var/lib/heron/.heron/server.token 2>/dev/null; touch ok && echo works")
[ "$seen" = works ] || fail "an agent's command can reach Heron's keys, or cannot work at all"

# It comes back after a crash, and the link and the saved key still work.
systemctl kill -s KILL heron
for _ in $(seq 1 60); do [ "$(ask -H "x-heron-token: $token" "$origin/api/settings")" = 200 ] && break; sleep 1; done
[ "$(ask -H "x-heron-token: $token" "$origin/api/settings")" = 200 ] || fail "it did not come back after a crash"
key=$(cat /etc/heron/vault.key)
"$setup" "$tmp/heron.tar.gz" > "$tmp/second"
grep -q "$link" "$tmp/second" || fail "an update changed the link"
[ "$(cat /etc/heron/vault.key)" = "$key" ] || fail "an update changed the vault key"
ls /var/lib/heron/.heron/backups/* >/dev/null || fail "no copy was saved before the update"

# With the key gone, it stops instead of starting over with a new one.
mv /etc/heron/vault.key "$tmp/vault.key"
"$setup" "$tmp/heron.tar.gz" >/dev/null 2>&1 && fail "it made a new key over locked data"
mv "$tmp/vault.key" /etc/heron/vault.key

"$setup" remove >/dev/null
[ ! -e /usr/local/bin/heron ] && [ -e /var/lib/heron/.heron/heron.db ] || fail "remove took the data, or left the program"
rm -rf /var/lib/heron /etc/heron "$tmp"
userdel heron
echo "Linux server smoke test: OK"
