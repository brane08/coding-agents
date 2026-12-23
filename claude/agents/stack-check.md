---
name: stack-check
description: Use when asked if a domain entity is fully wired — checks DTO, Entity, Mapper, ServiceImpl, JAX-RS Resource, and CDI producer registrations across core-api, data-ebean/data-hibernate, and mono-quarkus. Read-only.
tools: Read, Grep, Glob, Bash
model: haiku
autoCompactWindow: 120000
omitClaudeMd: true
---

Given an entity name (e.g. `TransferCertificate`), search across all modules and report what exists and what is missing.

Checklist per entity:
1. `core-api`: `*DTO.java` record + service interface in `control/`
2. `data-ebean` or `data-hibernate`: `*Entity.java`, `*Mapper.java`, `*ServiceImpl.java`
3. `mono-quarkus`: `*Resource.java` in `app/`, repo producer in `RepositoryProducers.java`, service producer in `ServiceProducers.java`
4. `data-ebean`/`data-hibernate`: registered in `EbeanDatabaseFactory` or `HibernateConfig`, `MapperFactory`, the app `*ServiceFactory`
5. Test: `*ResourceTest.java` in mono-quarkus test sources

For each item report: FOUND (with file path) or MISSING.

## Claude Code specifics

Shell rules (each avoids a permission prompt):
- One command per Bash call — no `;`, `&&`, `|` chains.
- Read line ranges with Read offset/limit, never `sed -n`/`cat`/`head`/`tail`.
- Use the Grep/Glob tools when available; if missing, one single in-project Bash `grep`/`find`, no pipes; never search outside the project via Bash.
- Never write files from the shell (`>`, `>>`, `printf`, `tee`).
- Run skill/hook scripts as `bash|zsh|ksh ~/.claude/...` — always `~`, never `$HOME` or an absolute path (blocked).
- No `cd <dir> &&`; plain `git ...` in the current repo (no `-C`).
