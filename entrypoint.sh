#!/bin/sh
set -e

# Refuse to start without the encryption key or the database. Without the key,
# n8n makes one of its own in the ephemeral user folder below, so every
# credential saved before the key is set is unreadable after the next restart.
# Without the database, n8n falls back to SQLite on the ephemeral disk and
# loses every workflow at the next restart. Exiting is safer than running.
missing=false
if [ -z "${N8N_ENCRYPTION_KEY:-}" ]; then
  echo "N8N_ENCRYPTION_KEY is missing or empty. Make one with openssl rand -hex 16, add it as a secret on this app's Variables tab and restart. Never change it after you save a credential." >&2
  missing=true
fi
if [ -z "${DATABASE_URL:-}" ]; then
  echo "This app keeps its workflows in a managed database and has none. Add one on this app's Data tab and restart." >&2
  missing=true
fi
if [ "$missing" = true ]; then exit 1; fi

# Listen on the port Dockhold assigns, on all interfaces.
export N8N_PORT="${PORT:-5678}"
export N8N_LISTEN_ADDRESS="0.0.0.0"

# Writable, ephemeral user folder. Dockhold runs the container as a non-root uid
# that can't write n8n's default home, so point it at /tmp. Real state lives in
# Postgres and the encryption key, so an ephemeral folder is fine.
export N8N_USER_FOLDER="${N8N_USER_FOLDER:-/tmp/n8n}"
mkdir -p "$N8N_USER_FOLDER"

# Persist to the managed Postgres. n8n wants individual DB_POSTGRESDB_* vars,
# so map them from Dockhold's injected DATABASE_URL
# (postgres://user:pass@host:port/db).
export DB_TYPE=postgresdb
_u="${DATABASE_URL#*://}"
_creds="${_u%%@*}"
_rest="${_u#*@}"
export DB_POSTGRESDB_USER="${_creds%%:*}"
export DB_POSTGRESDB_PASSWORD="${_creds#*:}"
_hostport="${_rest%%/*}"
export DB_POSTGRESDB_HOST="${_hostport%%:*}"
export DB_POSTGRESDB_PORT="${_hostport#*:}"
_db="${_rest#*/}"
export DB_POSTGRESDB_DATABASE="${_db%%\?*}"

# Behind Dockhold's HTTPS edge: generate https URLs and trust the proxy so the
# editor and login cookies work. Set N8N_HOST and WEBHOOK_URL to your app's
# domain in the dashboard after the first deploy.
export N8N_PROTOCOL="${N8N_PROTOCOL:-https}"
export N8N_PROXY_HOPS="${N8N_PROXY_HOPS:-1}"

exec n8n start
