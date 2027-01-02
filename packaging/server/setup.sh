#!/usr/bin/env bash
# Heron on a Linux server of your own, so your bots keep working while your computer is off.
#
# For a fresh Debian 12 or 13, or Ubuntu 24.04 or later, 64-bit Intel or AMD. Run it on the server:
#
#   sudo ./setup.sh Heron-linux-x64.tar.gz   install Heron, or update it; safe to run again
#   sudo ./setup.sh link                     print the private link to open it
#   sudo ./setup.sh signin                   sign in to Claude on the server, for Heron
#   sudo ./setup.sh phone                    show the code that pairs your iPhone
#   sudo ./setup.sh timezone Europe/Berlin   the time zone for "every day at 8" and quiet hours
#   sudo ./setup.sh backup                   save a copy of Heron's data
#   sudo ./setup.sh logs                     what it is doing
#   sudo ./setup.sh remove                   remove the program; your data stays
#
# Heron runs as an account of its own, called heron. It listens only inside the server: you reach it
# through ssh. No port is opened to the internet.
set -euo pipefail

BIN=/usr/local/bin/heron
KEY_DIR=/etc/heron
KEY="$KEY_DIR/vault.key"
DATA=/var/lib/heron
UNIT=/etc/systemd/system/heron.service
# Kept apart from the unit, so that an update leaves it alone.
ZONE_FILE="$UNIT.d/timezone.conf"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

say() { printf '%s\n' "$*"; }
die() { printf 'Stopped: %s\n' "$*" >&2; exit 1; }
as_heron() { (cd "$DATA" && exec runuser -u heron -- env HOME="$DATA" HERON_HOME="$DATA/.heron" HERON_VAULT_KEY_FILE="$KEY" PATH="$DATA/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@"); }
need_install() { [ -x "$BIN" ] && id heron >/dev/null 2>&1 || die "Heron is not installed here yet."; }

sandbox_works() { runuser -u heron -- bwrap --ro-bind / / --dev-bind /dev /dev --tmpfs /tmp --unshare-user --unshare-pid --proc /proc --cap-drop ALL true 2>/dev/null; }

# Whether Heron itself answers at its private link. The token stays out of command lines, which other
# accounts can read.
answers() {
  local link port token status
  link="$(as_heron "$BIN" link 2>/dev/null)" || return 1
  [[ "$link" =~ ^http://127\.0\.0\.1:([0-9]+)/\?token=([^[:space:]]+) ]] || return 1
  port="${BASH_REMATCH[1]}" token="${BASH_REMATCH[2]}"
  (
    exec 3<>"/dev/tcp/127.0.0.1/$port" || exit 1
    printf 'GET /api/settings HTTP/1.1\r\nHost: 127.0.0.1:%s\r\nx-heron-token: %s\r\nConnection: close\r\n\r\n' "$port" "$token" >&3
    IFS= read -r -t 5 status <&3 && [[ "$status" == HTTP/1.?" 200"* ]]
  ) 2>/dev/null
}

process() { systemctl show -p MainPID --value heron; }

# Ubuntu stops programs from making the private spaces bubblewrap needs, unless a profile allows it.
# This allows it for bubblewrap alone, not for everything.
allow_bubblewrap() {
  [ -d /etc/apparmor.d ] && command -v apparmor_parser >/dev/null 2>&1 || return 0
  cat > /etc/apparmor.d/heron-bwrap <<'PROFILE'
abi <abi/4.0>,
include <tunables/global>

profile heron-bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
}
PROFILE
  apparmor_parser -r /etc/apparmor.d/heron-bwrap
}

install_heron() {
  local package="$1" work new pid
  [ -f "$package" ] || die "There is no file $package. Give the Heron-linux-x64.tar.gz you downloaded."
  [ "$(uname -m)" = x86_64 ] || die "This Heron package is for 64-bit Intel and AMD servers, and this one is $(uname -m)."
  command -v systemctl >/dev/null 2>&1 || die "This server has no systemd. Use Debian or Ubuntu."
  command -v apt-get >/dev/null 2>&1 || die "This script knows Debian and Ubuntu only."

  work="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" EXIT
  tar -xzf "$package" -C "$work" --no-same-owner Heron-linux-x64/heron || die "$package is not a Heron package."
  new="$work/Heron-linux-x64/heron"
  # Tried out before anything on the server changes.
  "$new" --version >/dev/null || die "This Heron does not run on this server. It may need a newer Debian or Ubuntu."

  say "Installing what Heron needs..."
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq bubblewrap git ca-certificates openssl tzdata >/dev/null

  id heron >/dev/null 2>&1 || useradd --system --create-home --home-dir "$DATA" --shell /usr/sbin/nologin heron
  chmod 700 "$DATA"
  # Below $DATA everything belongs to the heron account, so that account makes it, not root.
  runuser -u heron -- mkdir -p -m 700 "$DATA/.heron" "$DATA/work"

  sandbox_works || allow_bubblewrap
  sandbox_works || die "The sandbox (bubblewrap) does not work on this server, and Heron does not run without it."

  # Made once. Without this key the saved sign-ins and chats cannot be read, so it is never replaced.
  install -d -o root -g heron -m 750 "$KEY_DIR"
  if [ ! -s "$KEY" ]; then
    [ ! -e "$DATA/.heron/vault.json" ] || die "$KEY is gone, but Heron still has data locked with it. Put the key back from your copy."
    (umask 077 && openssl rand -hex 32 > "$KEY.new")
    chown root:heron "$KEY.new"
    chmod 640 "$KEY.new"
    mv "$KEY.new" "$KEY"
  fi

  if [ -x "$BIN" ] && [ -e "$DATA/.heron/heron.db" ]; then
    say "Saving a copy of Heron's data before the update..."
    as_heron "$BIN" backup
  fi
  # Renamed into place, so a running Heron is never half replaced.
  install -m 755 "$new" "$BIN.new"
  mv -f "$BIN.new" "$BIN"
  install -m 644 "$HERE/heron.service" "$UNIT"
  systemctl daemon-reload
  systemctl enable --quiet heron
  systemctl restart heron
  for _ in $(seq 1 60); do
    pid="$(process)"
    # Twice from the same process: one that starts and stops again and again is not running.
    if systemctl is-active --quiet heron && answers && sleep 3 && [ "$(process)" = "$pid" ] && answers; then
      say ""
      say "Heron is running, and starts again by itself after a restart of the server."
      say "Keep a copy of $KEY somewhere safe. Without it, Heron's data cannot be read."
      say ""
      say "\"Every day at 8\", the morning brief and quiet hours use the time zone $(zone_in_use)."
      say "To use another one: sudo ./setup.sh timezone Europe/Berlin"
      say ""
      as_heron "$BIN" link
      return
    fi
    sleep 1
  done
  journalctl -u heron -n 20 --no-pager >&2 || true
  die "Heron did not start. Its last messages are above."
}

# The zone Heron was given here, or the server's own, which is usually UTC.
zone_in_use() {
  local zone=""
  [ ! -s "$ZONE_FILE" ] || zone="$(sed -n 's/^Environment=TZ=//p' "$ZONE_FILE")"
  [ -n "$zone" ] || zone="$(readlink -f /etc/localtime 2>/dev/null | sed -n 's#^.*/zoneinfo/##p')"
  printf '%s' "${zone:-UTC}"
}

set_zone() {
  local zone="$1"
  need_install
  [ -n "$zone" ] || { say "Heron uses the time zone $(zone_in_use). To change it, add a name such as Europe/Berlin or America/New_York."; return; }
  # Only a name from the system's own list goes into the service.
  [[ "$zone" =~ ^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9][A-Za-z0-9_+-]*)*$ ]] && [ -f "/usr/share/zoneinfo/$zone" ] && [ "$(head -c 4 "/usr/share/zoneinfo/$zone")" = TZif ] ||
    die "There is no time zone called $zone. Names look like Europe/Berlin; timedatectl list-timezones prints them all."
  mkdir -p "$(dirname "$ZONE_FILE")"
  printf '[Service]\nEnvironment=TZ=%s\n' "$zone" > "$ZONE_FILE"
  systemctl daemon-reload
  systemctl restart heron
  say "Heron now uses the time zone $zone. A job that is already planned runs once more at its old time, and then at the new one."
}

signin() {
  need_install
  as_heron sh -c 'command -v claude' >/dev/null || die "Claude Code is not installed for the heron account. The guide (docs/features/cloud-bots.md) says how."
  as_heron claude auth login
}

remove() {
  systemctl disable --now heron 2>/dev/null || true
  rm -f "$UNIT" "$BIN" "$ZONE_FILE"
  rmdir "$UNIT.d" 2>/dev/null || true
  systemctl daemon-reload
  say "Heron is removed. Your data is still in $DATA and its key in $KEY_DIR. Delete both to erase everything."
}

[ "$(id -u)" = 0 ] || die "Run this with sudo."
case "${1:-}" in
  link) need_install; as_heron "$BIN" link ;;
  signin) signin ;;
  phone) need_install; as_heron "$BIN" phone pair ;;
  timezone) set_zone "${2:-}" ;;
  backup) need_install; as_heron "$BIN" backup ;;
  logs) journalctl -u heron -n 200 --no-pager ;;
  remove) remove ;;
  "" | -h | --help) sed -n '2,19s/^# \{0,1\}//p' "${BASH_SOURCE[0]}" ;;
  *) install_heron "$1" ;;
esac
