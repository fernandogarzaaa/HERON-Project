#!/usr/bin/env bash
# Your own meeting server for Heron's agents.
#
# It downloads Attendee (https://github.com/attendee-labs/attendee, Elastic License 2.0), builds it
# with Docker on this computer, and prints the key to paste on Heron's Calls screen. Only this
# computer can reach it. Nothing is installed outside Docker and this script's own folder.
#
#   setup.sh          build and start it, or update it; safe to run again
#                     (HERON_MEETING_SERVER_PORT=8017 setup.sh gives it another port, which it keeps)
#   setup.sh zoom     save your Zoom app's details, needed for Zoom calls
#   setup.sh key      make a new key (the old one stops working)
#   setup.sh stop     stop it; "setup.sh start" brings it back
#   setup.sh logs     what it is doing
#   setup.sh remove   delete it and everything it kept
set -euo pipefail

# The version Heron was written for. The edits below are checked against it.
ATTENDEE_REPO="${ATTENDEE_REPO:-https://github.com/attendee-labs/attendee.git}"
ATTENDEE_COMMIT="2b59e3e36a197356613a9e0b9ad78d6e3452960d"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOME_DIR="${HERON_MEETING_SERVER_DIR:-$HERE/server}"
SRC="$HOME_DIR/attendee"
# The port chosen at setup is in the compose file, and every later command uses that one.
SAVED_PORT="$(sed -n 's/^    ports: \["127\.0\.0\.1:\([0-9]*\):8000"\]$/\1/p' "$HOME_DIR/compose.yaml" 2>/dev/null || true)"
PORT="${SAVED_PORT:-8000}"

say() { printf '%s\n' "$*"; }
die() { printf 'Stopped: %s\n' "$*" >&2; exit 1; }
compose() { docker compose --project-name heron-meeting-server --project-directory "$HOME_DIR" -f "$HOME_DIR/compose.yaml" "$@"; }

need_docker() {
  command -v docker >/dev/null 2>&1 || die "Docker is not installed. Get Docker Desktop from https://www.docker.com/products/docker-desktop/ and run this again."
  docker info >/dev/null 2>&1 || die "Docker is not running. Open Docker Desktop, wait until it says it is running, and run this again."
  docker compose version >/dev/null 2>&1 || die "This Docker has no \"docker compose\". Update Docker and run this again."
}
need_server() { [ -f "$HOME_DIR/compose.yaml" ] || die "There is no meeting server here yet. Run this script without a word after it first."; }

random() { LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c "$1" || true; }

# Whether this script made the file or folder that is there.
made_here() { grep -qs "Heron's setup script" "$1"; }

check_folder() {
  local move="Move it, or set HERON_MEETING_SERVER_DIR to another folder."
  [ ! -e "$HOME_DIR/compose.yaml" ] || made_here "$HOME_DIR/compose.yaml" || die "$HOME_DIR/compose.yaml is not Heron's. $move"
  [ -z "$(ls -A "$SRC" 2>/dev/null)" ] || made_here "$SRC/MODIFIED.md" || die "$SRC is not Heron's copy of Attendee. $move"
}

download() {
  command -v git >/dev/null 2>&1 || die "git is not installed."
  if made_here "$SRC/MODIFIED.md" && [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)" = "$ATTENDEE_COMMIT" ]; then
    git -C "$SRC" checkout -q -- .
    be_open "$SRC"
    return
  fi
  say "Downloading Attendee..."
  # Made ready beside the old copy, which stays until the new one is complete.
  NEW="$(mktemp -d "$HOME_DIR/.attendee.XXXXXX")"
  trap 'rm -rf "$NEW"' EXIT
  git -C "$NEW" init -q
  git -C "$NEW" fetch -q --depth 1 "$ATTENDEE_REPO" "$ATTENDEE_COMMIT"
  git -C "$NEW" -c advice.detachedHead=false checkout -q FETCH_HEAD
  be_open "$NEW"
  chmod 755 "$NEW"
  rm -rf "$SRC"
  mv "$NEW" "$SRC"
}

# Attendee hides from meeting services that its browser is run by a program. Heron's agents say
# openly that they are AI, so those three things are taken out. A service may turn the agent away
# more often because of it.
be_open() {
  local copy="$1"
  local adapter="$copy/bots/web_bot_adapter/web_bot_adapter.py" docker_file="$copy/Dockerfile"
  sed -e '/--disable-blink-features=AutomationControlled/d' -e '/"excludeSwitches", \["enable-automation"\]/d' "$adapter" > "$adapter.new"
  sed -e '/^COPY bots\/web_bot_adapter\/patch_chromedriver.py /d' -e '/^RUN python3 \/tmp\/patch_chromedriver.py /,/rm \/tmp\/patch_chromedriver.py$/d' "$docker_file" > "$docker_file.new"
  [ $(( $(wc -l < "$adapter") - $(wc -l < "$adapter.new") )) -eq 2 ] || die "Attendee's browser settings are not where Heron expects them. Nothing was started."
  [ $(( $(wc -l < "$docker_file") - $(wc -l < "$docker_file.new") )) -eq 4 ] || die "Attendee's Dockerfile is not what Heron expects. Nothing was started."
  { say "# Modified by Heron's setup script: the browser no longer hides that a program runs it."; cat "$adapter.new"; } > "$adapter"
  { say "# Modified by Heron's setup script: chromedriver is used as it was published."; cat "$docker_file.new"; } > "$docker_file"
  rm "$adapter.new" "$docker_file.new"
  cat > "$copy/MODIFIED.md" <<'NOTICE'
This copy of Attendee was modified by Heron's setup script (packaging/meeting-server/setup.sh).

- `bots/web_bot_adapter/web_bot_adapter.py`: two Chrome options that hide automation are removed.
- `Dockerfile`: chromedriver is no longer patched to hide automation.

Attendee is (c) Attendee Labs, LLC, under the Elastic License 2.0. See LICENSE.
NOTICE
}

settings() {
  if [ ! -f "$HOME_DIR/.env" ]; then
    (
      umask 077
      cat > "$HOME_DIR/.env" <<ENV
DJANGO_SECRET_KEY=$(random 50)
CREDENTIALS_ENCRYPTION_KEY=$(head -c 32 /dev/urandom | base64 | tr -d '\n' | tr '+/' '-_')
POSTGRES_PASSWORD=$(random 32)
ENV
    )
  fi
  cat > "$HOME_DIR/compose.yaml" <<YAML
# Written by Heron's setup script. Changes here are replaced the next time it runs.
x-attendee: &attendee
  image: heron-meeting-server
  platform: linux/amd64
  env_file: .env
  environment: &environment
    DJANGO_SETTINGS_MODULE: attendee.settings.production
    POSTGRES_HOST: postgres
    POSTGRES_DB: attendee
    POSTGRES_USER: attendee
    REDIS_URL: redis://redis:6379/5
    ALLOWED_HOSTS: localhost,127.0.0.1
    SITE_DOMAIN: localhost:$PORT
    CSRF_TRUSTED_ORIGINS: http://localhost:$PORT
    # It is reached from this computer only, without a certificate.
    DJANGO_SSL_REQUIRE: "false"
    POSTGRES_SSL_REQUIRE: "false"
    DISABLE_SIGNUP: "true"
    DISABLE_EMAIL: "true"
    DISABLE_ADMIN: "true"
    ENABLE_CHROME_SANDBOX: "false"
    ENABLE_WAITING_ROOM_STATE_FOR_WEB_BOTS: "true"
    # Heron asks for no recordings. There is no storage for any: this address answers nobody.
    AWS_ENDPOINT_URL: http://127.0.0.1:9
    AWS_RECORDING_STORAGE_BUCKET_NAME: none
    AWS_ACCESS_KEY_ID: none
    AWS_SECRET_ACCESS_KEY: none
    AWS_DEFAULT_REGION: us-east-1
  restart: unless-stopped
  depends_on:
    postgres: {condition: service_healthy}
    redis: {condition: service_healthy}

services:
  app:
    <<: *attendee
    build: ./attendee
    entrypoint: []
    command: gunicorn attendee.wsgi --bind 0.0.0.0:8000 --workers 2 --timeout 60
    ports: ["127.0.0.1:$PORT:8000"]
  worker:
    <<: *attendee
    # Each call takes one of these for as long as it lasts, and Heron runs at most three.
    command: celery -A attendee worker -l INFO --concurrency 5
    # A call is told to leave before the browser is closed on it.
    stop_grace_period: 60s
  scheduler:
    <<: *attendee
    entrypoint: []
    command: python manage.py run_scheduler
  postgres:
    image: postgres:15-alpine
    environment:
      POSTGRES_DB: attendee
      POSTGRES_USER: attendee
      POSTGRES_PASSWORD: \${POSTGRES_PASSWORD}
    volumes: ["postgres:/var/lib/postgresql/data"]
    healthcheck: {test: ["CMD-SHELL", "pg_isready -U attendee"], interval: 3s, retries: 40}
    restart: unless-stopped
  redis:
    image: redis:7-alpine
    healthcheck: {test: ["CMD", "redis-cli", "ping"], interval: 3s, retries: 40}
    restart: unless-stopped

volumes:
  postgres:
YAML
}

# Runs Python inside Attendee. What it prints after "RESULT " is the answer.
inside() { compose exec -T "$@" app python manage.py shell; }

make_key() {
  local key
  key="$(inside <<'PY' | sed -n 's/^.*RESULT //p' | tail -1
from accounts.models import Organization
from bots.models import ApiKey, Project
from django.utils import timezone
org, _ = Organization.objects.get_or_create(name="Heron")
Organization.objects.filter(pk=org.pk).update(centicredits=2_000_000_000)
project, _ = Project.objects.get_or_create(name="Heron", organization=org)
_ = ApiKey.objects.filter(project=project, disabled_at__isnull=True).update(disabled_at=timezone.now())
_, key = ApiKey.create(project=project, name="Heron")
print("RESULT " + key)
PY
)"
  [ ${#key} -ge 20 ] || die "Attendee gave no key. Look at: $0 logs"
  # On the computer Heron runs on, the Calls screen picks this up by itself and deletes the file.
  ( umask 077; printf '{"address":"http://localhost:%s","key":"%s"}\n' "$PORT" "$key" > "$HERE/connect.json" )
  say ""
  say "Your meeting server is ready."
  say ""
  say "  Address  http://localhost:$PORT"
  say "  Key      $key"
  say ""
  say "In Heron, open Calls and press Connect. If it asks, paste these two there."
}

start() {
  say "Starting..."
  compose up -d --remove-orphans
  local tries=0
  until curl -fsS -o /dev/null "http://127.0.0.1:$PORT/health/" 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 90 ] || die "It did not start within three minutes. Look at: $0 logs"
    sleep 2
  done
}

case "${1:-setup}" in
  setup)
    PORT="${HERON_MEETING_SERVER_PORT:-$PORT}"
    need_docker
    check_folder
    mkdir -p "$HOME_DIR"
    case "$(uname -m)" in
      arm64 | aarch64) say "Attendee is made for Intel processors, so this computer translates it. That works, but it is slower: if calls stutter, run this on a small Linux computer instead." ;;
    esac
    download
    settings
    say "Building. The first time this downloads a few gigabytes and can take half an hour."
    compose build app
    compose run --rm app python manage.py migrate --noinput
    start
    make_key
    ;;
  start) need_docker; need_server; start; say "Running at http://localhost:$PORT" ;;
  stop) need_docker; need_server; compose stop; say "Stopped." ;;
  key) need_docker; need_server; make_key ;;
  logs) need_docker; need_server; compose logs --tail 200 -f app worker scheduler ;;
  zoom)
    need_docker
    need_server
    say "Zoom only lets a bot in through an app of your own. Make a General app at"
    say "https://marketplace.zoom.us/develop/create, turn on Meeting SDK under Features > Embed,"
    say "and copy its Client ID and Client Secret."
    printf 'Client ID: '
    IFS= read -r ZOOM_ID
    printf 'Client Secret (it stays hidden): '
    IFS= read -rs ZOOM_SECRET
    say ""
    [ -n "$ZOOM_ID" ] && [ -n "$ZOOM_SECRET" ] || die "Both are needed. Nothing was saved."
    export ZOOM_ID ZOOM_SECRET
    inside -e ZOOM_ID -e ZOOM_SECRET <<'PY' | grep -q "RESULT saved" || die "They could not be saved. Look at: $0 logs"
import os
from bots.models import Credentials, Project
project = Project.objects.get(name="Heron")
credentials, _ = Credentials.objects.get_or_create(project=project, credential_type=Credentials.CredentialTypes.ZOOM_OAUTH)
credentials.set_credentials({"client_id": os.environ["ZOOM_ID"].strip(), "client_secret": os.environ["ZOOM_SECRET"].strip()})
print("RESULT saved")
PY
    say "Saved. Until Zoom has reviewed your app, agents can join only calls that your own Zoom account hosts."
    ;;
  remove)
    need_docker
    need_server
    check_folder
    printf 'This deletes the meeting server and everything it kept. Type yes to go on: '
    IFS= read -r SURE
    [ "$SURE" = "yes" ] || die "Nothing was deleted."
    compose down --volumes --rmi local
    rm -rf "$SRC" "$HOME_DIR/.env" "$HOME_DIR/compose.yaml" "$HERE/connect.json"
    say "Deleted."
    ;;
  *) sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed -e '/^set/d' -e 's/^# \{0,1\}//'; exit 1 ;;
esac
