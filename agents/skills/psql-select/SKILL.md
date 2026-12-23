---
name: psql-select
description: Run read-only SQL (SELECT, EXPLAIN, SHOW, WITH) against the local Postgres through a wrapper that blocks writes. Use for ANY read-only database query, such as row counts, data checks, schema lookups and verifying test data, in every project. Use it instead of plain psql for reads.
compatibility: Requires bash (the script re-execs itself into bash) and psql; a local Postgres on localhost with trust authentication.
metadata:
  version: "1.0"
---
# Read-only psql

Run: `bash ~/.agents/skills/psql-select/select.sh "<sql>"`
Other database: `bash ~/.agents/skills/psql-select/select.sh <db> "<sql>"`

The local Postgres is trusted, so any database on it works from any project (prore, prore_test, pagila, sakila, ...).
Defaults: host localhost, user postgres, db prore, unaligned tuples-only output (`-A -t`). No password; never set `PGPASSWORD`.

- Only these two forms are accepted (no psql options or connection strings). For a read-only role, run this directory's `readonly-role.sql` once and set `PSQL_SELECT_USER=claude_ro`.
- One statement per call; `;` inside the SQL is blocked. Operators like `||` are fine.
- SQL must start with SELECT, EXPLAIN, SHOW or WITH; the session is also read-only server-side.
- INSERT/UPDATE/DELETE/DDL need plain `psql` (prompts, by design). Never use plain `psql` for a read.
- Never point it at a remote or prod host.
