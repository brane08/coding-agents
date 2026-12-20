# Single local DB seed/reset script

One self-contained entry point (`database/seed.sh`) for every local seed/reset task on a dev Postgres,
instead of several scripts people and agents must remember. Reference impl: academy `database/seed.sh`.

## Why one script
- One thing to document, one thing to allow-list (`Bash(bash database/seed.sh*)`), one log.
- Guards live in one place; no wrapper chain (a wrapper that calls the old scripts hides which
  command actually runs and doubles the permission surface).
- Agents can't re-route a denied command through a second script (auto-mode rule), so one
  stable, reviewed path is what an allow rule should name.

## Commands (verb first, destructive flag explicit)
| Command | Does |
|---|---|
| `status` | read-only: table counts + Flyway version per schema |
| `test` | drop/recreate the test schema, migrate, load the test seed |
| `dev` | create schema if missing, migrate, build the loader jar if missing, run the loader (no drop) |
| `dev --reset --yes` | as `dev`, after dropping/recreating the dev schema |
| `all [--reset --yes]` | `test` then `dev` |

## Rules
- Local host only (`localhost|127.0.0.1|::1`), fixed database, fixed schema names; refuse anything else.
- Any `DROP SCHEMA` needs `--yes`; destructive intent is two words (`--reset --yes`), not a default.
- Idempotent default: `dev` re-runs migrate + loader without dropping; `--reset` is opt-in.
- Schema-agnostic SQL: pass the schema via Flyway `-Ddb.schema` / `PGOPTIONS=-c search_path=` / loader `DB_SCHEMA`;
  never hardcode it in migration files.
- Pin loader connection env (`DB_HOST/DB_PORT/DB_NAME/DB_SCHEMA`) in the script so a stray shell var can't retarget it.
- Loader flags via env (`LOADER_ARGS`, default `--mode=generate`); keep modes (`sql|bulk|upsert`) reachable that way.
- Build the jar only if missing (`mvn -q package -pl <loader> -am -DskipTests`).
- Log to `<project>/.claude/logs/seed.log` (never `/tmp`), `tee -a` with `set -o pipefail` so failures still exit non-zero.
- bash only, `set -euo pipefail`; check with `bash -n`.

## Permissions
- Allow the script path, not the parts: `Bash(bash database/seed.sh*)`. To keep the drop prompting,
  allow `status*`, `test*` and `dev` (exact) separately instead of the glob.
- Allow rules live in the config repo profile files (`settings.<profile>.json`, synced to `~/.claude`), not in a
  gitignored project `.claude/`.
- Whether an allow rule overrides an auto-mode classifier denial of the loader jar is unverified (2026-12-20,
  `delegation-audit-log.md`); confirm in a fresh session after adding the rule.

## Gotchas
- Loader tests need the test schema built first (grocery-shop: 14 loader tests failed on a build without `-DskipTests`
  before `grocery_test` existed): seed the test schema before `mvn package` without `-DskipTests`.
- A baseline fold changes the V1.0_00 checksum: use `dev --reset --yes` (and `test`), never `flyway:repair`.
