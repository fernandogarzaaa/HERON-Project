#!/usr/bin/env bash
# Runs the server setup script's wait for Heron against pretend system tools and a small stand-in for
# Heron. Nothing is installed or started; tests/linux-server-smoke.sh does that on a throwaway machine.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
server=""
trap '[ -z "$server" ] || kill "$server" 2>/dev/null || true; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; cat "$tmp/out" >&2 2>/dev/null || true; exit 1; }
mkdir -p "$tmp/bin" "$tmp/etc" "$tmp/data/.heron" "$tmp/usr" "$tmp/Heron-linux-x64" "$tmp/script"

cat > "$tmp/Heron-linux-x64/heron" <<'SH'
#!/usr/bin/env bash
[ "$1" != link ] || echo "http://127.0.0.1:$(cat "$FAKE/port")/?token=abc123"
SH
chmod +x "$tmp/Heron-linux-x64/heron"
tar -C "$tmp" -czf "$tmp/heron.tar.gz" Heron-linux-x64

# The service is always "active". Its process id changes at every look when CRASHES is set.
cat > "$tmp/bin/systemctl" <<'SH'
#!/usr/bin/env bash
case "$1" in
  show) if [ -n "${CRASHES:-}" ]; then echo "$RANDOM$RANDOM"; else echo 4242; fi ;;
esac
SH
cat > "$tmp/bin/runuser" <<'SH'
#!/usr/bin/env bash
shift 3
exec "$@"
SH
cat > "$tmp/bin/uname" <<'SH'
#!/usr/bin/env bash
echo x86_64
SH
for tool in apt-get bwrap journalctl useradd chown sleep apparmor_parser; do printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/$tool"; done
printf '#!/usr/bin/env bash\n[ "$1" != -u ] || echo 0\n' > "$tmp/bin/id"
printf '#!/usr/bin/env bash\nfor last; do :; done\ncase " $* " in *" -d "*) mkdir -p "$last" ;; *) cp "${@: -2:1}" "$last" && chmod 755 "$last" ;; esac\n' > "$tmp/bin/install"
chmod +x "$tmp/bin/"*
sed -e "s#^BIN=.*#BIN=$tmp/usr/heron#" -e "s#^KEY_DIR=.*#KEY_DIR=$tmp/etc/heron#" -e "s#^DATA=.*#DATA=$tmp/data#" -e "s#^UNIT=.*#UNIT=$tmp/etc/heron.service#" \
  -e "s#PATH=\"\$DATA/.local/bin:#PATH=\"$tmp/bin:#" packaging/server/setup.sh > "$tmp/script/setup.sh"
cp packaging/server/heron.service "$tmp/script/"
[ "$(grep -c "$tmp" "$tmp/script/setup.sh")" = 5 ] || fail "a path of the real machine is left"
echo abc123 > "$tmp/data/.heron/server.token"

cat > "$tmp/server.py" <<'PY'
import http.server, sys
status = int(sys.argv[2])
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ok = self.path == "/api/settings" and self.headers.get("x-heron-token") == "abc123"
        self.send_response(status if ok else 401)
        self.end_headers()
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
open(sys.argv[1], "w").write(str(server.server_address[1]))
server.serve_forever()
PY
serve() {
  [ -z "$server" ] || { kill "$server"; wait "$server" 2>/dev/null || true; }
  rm -f "$tmp/port"
  python3 -I "$tmp/server.py" "$tmp/port" "$1" & server=$!
  while [ ! -s "$tmp/port" ]; do command sleep 0.1; done
}
setup() { env FAKE="$tmp" PATH="$tmp/bin:$PATH" "$@" bash "$tmp/script/setup.sh" "$tmp/heron.tar.gz" > "$tmp/out" 2>&1; }

echo 1 > "$tmp/port"
setup A=1 && fail "a service that answers nothing was called running"
grep -q "Heron did not start" "$tmp/out" || fail "it stopped for another reason"
serve 503
setup A=1 && fail "a service that answers with an error was called running"
serve 200
setup CRASHES=1 && fail "a service that keeps starting over was called running"
grep -q "Heron did not start" "$tmp/out" || fail "it stopped for another reason"
setup A=1 || fail "a working service was refused"
grep -q "Heron is running" "$tmp/out" || fail "it does not say that Heron runs"
grep -q "token=abc123" "$tmp/out" || fail "the link is missing"
grep -q "use the time zone" "$tmp/out" || fail "it does not say which time zone it uses"
zone() { env FAKE="$tmp" PATH="$tmp/bin:$PATH" bash "$tmp/script/setup.sh" timezone "$@" > "$tmp/out" 2>&1; }
for bad in Mars/Base ../../../etc/passwd "UTC
Environment=X=1" tzdata.zi zone.tab Europe; do
  zone "$bad" && fail "it took $bad as a time zone"
done
[ ! -e "$tmp/etc/heron.service.d/timezone.conf" ] || fail "a refused time zone was saved"
zone Europe/Berlin || fail "a real time zone was refused"
grep -qx "Environment=TZ=Europe/Berlin" "$tmp/etc/heron.service.d/timezone.conf" || fail "the time zone is not saved"
setup A=1 || fail "an update after choosing a time zone failed"
grep -q "use the time zone Europe/Berlin" "$tmp/out" || fail "an update lost the time zone"
echo "Server setup test: OK"
