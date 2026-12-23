---
description: Report the next Flyway migration version and which migrations are pending/applied (V1.0_XX numbering). Read-only — never runs migrate/clean/repair.
model: GPT-5.6 Luna
tools: ['read', 'search', 'execute']
---

List files in the migrations directory, find the highest V1.0_XX number, and report the next available version. Also run the `flyway-check` skill script (set the module if needed) to show pending vs applied status.

Steps:
1. Glob `database/release1.0/migrations/V*.sql` and `database/release1.0/tests/V*.sql` (plural dirs; test seed may be V2.0_xx)
2. Extract the sequence numbers, find max
3. Report: current max, next version number, and list any pending migrations from flyway:info output if asked
4. This agent is read-only: never run flyway:migrate, clean or repair (the main thread may, on local dev DBs).
