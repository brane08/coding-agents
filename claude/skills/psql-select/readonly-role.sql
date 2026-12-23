-- Run once as a superuser on the LOCAL dev Postgres (14+), then set PSQL_SELECT_USER=claude_ro
-- (shell environment, or "env" in ~/.claude/settings.json). psql-select then cannot write or call
-- superuser-only functions, whatever the SQL says.
CREATE ROLE claude_ro LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
GRANT pg_read_all_data TO claude_ro;
ALTER ROLE claude_ro SET default_transaction_read_only = on;
