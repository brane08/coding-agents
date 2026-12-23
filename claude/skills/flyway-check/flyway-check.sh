#!/bin/bash
[ -z "$BASH_VERSION" ] && exec bash "$0" "$@"
# Usage: flyway-check.sh [database] [module]
# Database precedence: argument > $DB_NAME > "prore". User: $DB_USER > "postgres".
# $DB_URL is used only when no database argument is given. Local hosts only. Local DBs use trust auth: no password handling.
# Maven runs from the project root ($CLAUDE_PROJECT_DIR, else the current directory);
# set FLYWAY_MODULE to a module path to pass -pl <module> -am; otherwise -N (root only).
set -euo pipefail

cd "${CLAUDE_PROJECT_DIR:-.}"

DB_NAME="${1:-${DB_NAME:-prore}}"
DB_HOST="${DB_HOST:-localhost}"
DB_PORT="${DB_PORT:-5432}"
if [ -n "${1:-}" ]; then
  DB_URL="jdbc:postgresql://${DB_HOST}:${DB_PORT}/${DB_NAME}"
else
  DB_URL="${DB_URL:-jdbc:postgresql://${DB_HOST}:${DB_PORT}/${DB_NAME}}"
fi
DB_USER="${DB_USER:-postgres}"

local_url='^jdbc:postgresql://(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?/[A-Za-z0-9_.-]*(\?[^[:space:]]*)?$'
if ! [[ "$DB_URL" =~ $local_url ]] || [[ "$DB_URL" == *[Hh][Oo][Ss][Tt]=* ]]; then
  echo "ERROR: flyway-check only reads a local database (localhost, 127.0.0.1, ::1); check DB_URL / DB_HOST"
  exit 2
fi

if [ "${2:-}" != "" ]; then FLYWAY_MODULE="$2"; fi
mod_args=()
if [ -n "${FLYWAY_MODULE:-}" ]; then
  if ! [[ "$FLYWAY_MODULE" =~ ^[A-Za-z0-9._,:/-]+$ ]]; then
    echo "ERROR: invalid FLYWAY_MODULE: $FLYWAY_MODULE"
    exit 2
  fi
  mod_args=(-pl "$FLYWAY_MODULE" -am)
else
  mod_args=(-N)
fi

LOGDIR="$(pwd)/.claude/logs"
mkdir -p "$LOGDIR"
[ -f "$LOGDIR/.gitignore" ] || printf '*\n' > "$LOGDIR/.gitignore"
LOG="$LOGDIR/flyway-check.log"

# mask secret values in the finished log
redact() {
  sed -E -e 's#([A-Za-z0-9_.-]*(TOKEN|SECRET|PASS|PWD|API_?KEY|token|secret|pass|api_?[Kk]ey)[A-Za-z0-9_.-]*)=[^[:space:];&]+#\1=<redacted>#g' \
         -e 's#(://[^/[:space:]:@]+:)[^/[:space:]@]+@#\1<redacted>@#g' \
         -e 's#([Bb]earer[[:space:]]+)[A-Za-z0-9._~+/=-]+#\1<redacted>#g' "$1" > "$1.tmp" && mv -f "$1.tmp" "$1"
}
set +e
mvn flyway:info \
  ${mod_args[@]+"${mod_args[@]}"} \
  -Dflyway.url="$DB_URL" \
  -Dflyway.user="$DB_USER" \
  > "$LOG" 2>&1
EXIT=$?
set -e
redact "$LOG"

OUT=$(grep -Ei "Version|State|Pending|current|Failed|Checksum|Migrations|Validate" "$LOG" | grep -v "^\[INFO\] ---" || true)
[ -z "$OUT" ] || printf '%s\n' "$OUT"
if [ "$EXIT" -ne 0 ]; then
  echo "flyway-check: mvn exited $EXIT; errors:"
  grep -E "^\[ERROR\]" "$LOG" | head -20 || true
  echo "(full log: $LOG)"
  exit "$EXIT"
fi
[ -n "$OUT" ] || { echo "flyway-check: no migration info in output (full log: $LOG)"; exit 1; }
