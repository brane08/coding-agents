#!/usr/bin/env bash
# Auto-approved wrapper for read-only psql queries.
# Allows a single SELECT, EXPLAIN, SHOW or WITH statement via one -c.
# Exits 1 (blocked) for anything else; the server also enforces read-only.
# Portable bash (works where zsh is not installed).
if [ -z "${BASH_VERSION-}" ]; then
  if command -v bash >/dev/null 2>&1; then exec bash "$0" "$@"; fi
  echo "psql-select: bash not found; install bash (this script is bash-syntax only)" >&2
  exit 127
fi

# Usage: select.sh "<sql>" | select.sh <db> "<sql>". Nothing else is accepted: psql options and
# conninfo strings can lift the read-only setting, run shell commands or reach other hosts.
# Always localhost, unaligned tuples-only. User: $PSQL_SELECT_USER (default postgres). The checks
# below cannot stop every server function a superuser can call: use a read-only role
# (readonly-role.sql) and set PSQL_SELECT_USER to it.
usage() { echo 'psql-select: usage: select.sh "<sql>" | select.sh <db> "<sql>" (no psql options; use plain psql)' >&2; exit 1; }
db=prore
case $# in
  1) sql="$1" ;;
  2) db="$1"; sql="$2" ;;
  *) usage ;;
esac
[[ "$db" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || usage
[[ -n "$sql" && "$sql" != -* ]] || usage
user="${PSQL_SELECT_USER:-postgres}"
[[ "$user" =~ ^[A-Za-z0-9_]+$ ]] || usage
unset PGHOSTADDR PGSERVICE PGSERVICEFILE
set -- -h localhost -U "$user" -d "$db" -A -t -c "$sql"

trimmed="${sql#"${sql%%[![:space:]]*}"}"
trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
body="${trimmed%;}"

if [[ "$body" == *";"* ]]; then
  echo "psql-select: blocked — multiple statements (';') not allowed. Use plain psql." >&2
  exit 1
fi

upper=$(printf '%s' "$body" | tr '[:lower:]' '[:upper:]')
first_word="${upper%%[[:space:](]*}"

for bad in SET_CONFIG PG_READ_ PG_LS_ PG_STAT_FILE PG_TERMINATE_BACKEND PG_CANCEL_BACKEND PG_RELOAD_CONF \
           PG_ROTATE_LOGFILE PG_SWITCH_WAL PG_PROMOTE LO_IMPORT LO_EXPORT DBLINK; do
  if [[ "$upper" == *"$bad"* ]]; then
    echo "psql-select: blocked — function that can change settings, read server files, reach other servers or end sessions ($bad). Use plain psql." >&2
    exit 1
  fi
done

case "$first_word" in
  SELECT|EXPLAIN|SHOW|WITH)
    PGOPTIONS="${PGOPTIONS:+$PGOPTIONS }-c default_transaction_read_only=on" exec psql -X "$@"
    ;;
  *)
    echo "psql-select: blocked — SQL starts with '$first_word', not a read-only statement. Use plain psql." >&2
    exit 1
    ;;
esac
