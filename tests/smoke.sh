#!/usr/bin/env bash
# Smoke test for the n8n-starter image, run the way Dockhold runs it: user
# 1001, every capability dropped, no privilege escalation, 1 GB of memory and
# no swap, a fixed PORT and a generated encryption key. Two restrictions go
# further than Dockhold does: there is no outbound network, so the app starts
# without downloading anything, and the root filesystem is read-only, so it
# writes only to /tmp. The database is a throwaway Postgres on the same
# isolated network. Nothing upstream is mocked.
#
# What it proves: the app refuses to start without N8N_ENCRYPTION_KEY or
# without a database, with one clear line each, and starts when both are
# there and writes its tables to that database (the control, so a refusal
# cannot pass on an image that never starts).
#
# Usage: tests/smoke.sh <image>
# Needs: docker, bash 4 or newer. Exits non-zero if any case fails.
set -euo pipefail

IMAGE=${1:?usage: tests/smoke.sh <image>}
CURL_IMAGE=curlimages/curl:8.16.0
PG_IMAGE=postgres:17.6-alpine
RUN="n8nsmoke-$$-$RANDOM"
NET="$RUN-net"
APP="$RUN-app"
CURL="$RUN-curl"
PG="$RUN-pg"
PORT=5678
URL="http://n8n:$PORT"

KEY_LINE="N8N_ENCRYPTION_KEY is missing or empty. Make one with openssl rand -hex 16, add it as a secret on this app's Variables tab and restart. Never change it after you save a credential."
DB_LINE="This app keeps its workflows in a managed database and has none. Add one on this app's Data tab and restart."

rand_hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }
KEY=$(rand_hex 16)
PG_PASSWORD=$(rand_hex 16)
DATABASE_URL="postgres://n8n:$PG_PASSWORD@pg:5432/n8n"

PASS_COUNT=0
FAIL_COUNT=0

pass() { echo "PASS  $1"; PASS_COUNT=$((PASS_COUNT + 1)); }
fail() {
  echo "FAIL  $1"
  FAIL_COUNT=$((FAIL_COUNT + 1))
  echo "----- container log ($APP) -----"
  docker logs "$APP" 2>&1 | tail -n 40 || true
  echo "-------------------------------"
}
report() { if [ "$2" = true ]; then pass "$1"; else fail "$1"; fi; }
info() { echo "INFO  $1"; }

cleanup() {
  docker rm -f "$APP" "$CURL" "$PG" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# start_app [docker run args...]: the fixed runtime shape plus whatever the
# case adds (the key, the database).
start_app() {
  docker rm -f "$APP" >/dev/null 2>&1 || true
  docker run -d --name "$APP" --network "$NET" --network-alias n8n \
    --user 1001:1001 --cap-drop ALL --security-opt no-new-privileges \
    --memory 1024m --memory-swap 1024m --read-only --tmpfs /tmp \
    -e "PORT=$PORT" "$@" "$IMAGE" >/dev/null
}

app_running() { [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" = true ]; }
app_logs() { docker logs "$APP" 2>&1 || true; }

# Prints the exit code once the container has exited, or "running".
wait_exit() {
  local i
  for i in $(seq 1 60); do
    if ! app_running; then docker inspect -f '{{.State.ExitCode}}' "$APP"; return 0; fi
    sleep 0.25
  done
  echo running
}

# Waits until /healthz/readiness answers 200 (the database is connected and
# migrated) or the container exits.
wait_health() {
  local i
  for i in $(seq 1 240); do
    app_running || return 1
    if docker exec "$CURL" curl -sf -m 3 -o /dev/null "$URL/healthz/readiness" 2>/dev/null; then return 0; fi
    sleep 0.5
  done
  return 1
}

# expect_refusal NAME EXPECTED_LOG [docker run args...]: the container must
# exit 1 and its whole log must be the expected text, so n8n never started.
expect_refusal() {
  local name=$1 expected=$2
  shift 2
  start_app "$@"
  local code ok=true
  code=$(wait_exit)
  [ "$code" = 1 ] || { ok=false; echo "  exit code: $code (want 1)"; }
  [ "$(app_logs)" = "$expected" ] || { ok=false; echo "  log differs from the expected refusal"; }
  report "$name" $ok
}

echo "==== n8n-starter smoke test: $IMAGE"
docker pull -q "$CURL_IMAGE" >/dev/null
docker pull -q "$PG_IMAGE" >/dev/null
docker network create --internal "$NET" >/dev/null
docker run -d --name "$CURL" --network "$NET" --entrypoint sh "$CURL_IMAGE" -c 'sleep 100000' >/dev/null
docker run -d --name "$PG" --network "$NET" --network-alias pg \
  -e POSTGRES_USER=n8n -e "POSTGRES_PASSWORD=$PG_PASSWORD" -e POSTGRES_DB=n8n "$PG_IMAGE" >/dev/null
info "n8n version: $(docker run --rm --entrypoint n8n "$IMAGE" --version)"

expect_refusal "refuses to start without N8N_ENCRYPTION_KEY" "$KEY_LINE" \
  -e "DATABASE_URL=$DATABASE_URL"
expect_refusal "refuses to start with an empty N8N_ENCRYPTION_KEY" "$KEY_LINE" \
  -e "N8N_ENCRYPTION_KEY=" -e "DATABASE_URL=$DATABASE_URL"
expect_refusal "refuses to start without a database" "$DB_LINE" \
  -e "N8N_ENCRYPTION_KEY=$KEY"
expect_refusal "names both when the key and the database are missing" "$KEY_LINE"$'\n'"$DB_LINE"

# Control: the same image and runtime shape starts when both are set.
for i in $(seq 1 60); do
  docker exec "$PG" pg_isready -U n8n -d n8n >/dev/null 2>&1 && break
  sleep 0.5
done
started=$(date +%s)
start_app -e "N8N_ENCRYPTION_KEY=$KEY" -e "DATABASE_URL=$DATABASE_URL"
if wait_health; then
  pass "starts with the key and the database (control)"
  info "healthy after $(( $(date +%s) - started )) s"
  info "memory after start: $(docker stats --no-stream --format '{{.MemUsage}}' "$APP")"
else
  fail "starts with the key and the database (control)"
fi
# The address parsing worked only if n8n created its tables in our Postgres.
tables=$(docker exec "$PG" psql -U n8n -d n8n -tAc \
  "select count(*) from information_schema.tables where table_name in ('credentials_entity', 'workflow_entity')" 2>/dev/null || echo 0)
report "keeps credentials and workflows in the database (control)" "$([ "$tables" = 2 ] && echo true || echo false)"

ok=true
log=$(app_logs)
if printf '%s' "$log" | grep -qF -- "$KEY"; then ok=false; echo "  log contains the key"; fi
if printf '%s' "$log" | grep -qF -- "$PG_PASSWORD"; then ok=false; echo "  log contains the database password"; fi
report "the log holds neither the key nor the database password" $ok

stop_started=$(date +%s)
docker stop -t 30 "$APP" >/dev/null
info "stop took $(( $(date +%s) - stop_started )) s, exit code $(docker inspect -f '{{.State.ExitCode}}' "$APP")"

echo "==== $PASS_COUNT passed, $FAIL_COUNT failed"
[ "$FAIL_COUNT" = 0 ]
