---
name: psql-select
description: >
  Use for ANY read-only database query (SELECT, EXPLAIN, SHOW, WITH) against the local Postgres: row counts, data checks, schema lookups, verifying test data. Always use this instead of plain psql, in every project and in subagents.
allowed-tools: Bash(bash ~/.claude/skills/psql-select/select.sh *)
---
# Read-only psql

Run: bash ~/.claude/skills/psql-select/select.sh "<sql>"
Other database: bash ~/.claude/skills/psql-select/select.sh <db> "<sql>"

The local Postgres is trusted, so any database on it works from any project (prore, pagila, sakila, ...); tests are a schema in prore (`<app>_test`), query `<schema>.<table>`.
Defaults: host localhost, user postgres, db prore, unaligned tuples-only output (`-A -t`). No password; never set `PGPASSWORD`.

- Use the short form above for reads. Plain `psql -h localhost|127.0.0.1` is allowed without a prompt (local dev DB only) and is for writes/DDL; read-only queries still go through select.sh; non-local hosts always prompt.
- Only these two forms are accepted (no psql options). `readonly-role.sql` here creates `claude_ro`; with `PSQL_SELECT_USER=claude_ro` set, the script cannot write or call superuser functions.
- One statement per call; `;` inside the SQL is blocked. Operators like `||` are fine.
- SQL must start with SELECT, EXPLAIN, SHOW or WITH; the session is also read-only server-side.
- INSERT/UPDATE/DELETE/DDL use plain `psql -h localhost|127.0.0.1` (no prompt). Never use plain `psql` for a read.
- Never point it at a remote or prod host.
