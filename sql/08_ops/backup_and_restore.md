# Session 3 recovery drill

Run this only against a **new, disposable lab database**. Use PostgreSQL 16
clients and a PostgreSQL 16 server. The scripts write a custom-format archive,
check that `pg_restore` can read its catalog, and refuse to overwrite an
existing archive or restore over an existing DB. Use a plain database name:
1–63 lowercase letters, digits, or underscores, starting with a letter. Both
wrappers reject URI/connection-string arguments before calling PostgreSQL so the
created target and the connection target cannot be interpreted differently.
Keep archives out of Git.

## Reproduce the drill in Git Bash

The example uses the existing local lab container on host port `55432`.
`psql` connects via that port; the archive wrappers run PostgreSQL 16 utilities
inside the container without a pseudo-terminal. If using a native PostgreSQL
16 installation, omit `PG_TOOL_CONTAINER` and set the usual `PG*` variables.

```bash
export PGHOST=127.0.0.1 PGPORT=55432 PGUSER=postgres
export PG_TOOL_CONTAINER=campus-session1-pg16
stamp=$(date +%s)
DRILL="campus_s3_drill_$stamp"
RESTORED="campus_s3_restore_$stamp"
ARCHIVE="$HOME/Downloads/$DRILL.dump"

createdb "$DRILL"
psql -X -d "$DRILL" -v ON_ERROR_STOP=1 -f sql/05_cdc/run_session2_cdc.sql
psql -X -d "$DRILL" -v ON_ERROR_STOP=1 -f sql/06_analytics/performance_q4.sql
psql -X -d "$DRILL" -v ON_ERROR_STOP=1 -f sql/07_security/01_row_level_security.sql
psql -X -d "$DRILL" -v ON_ERROR_STOP=1 -f sql/08_ops/verify_recovery.sql
bash sql/08_ops/backup.sh "$DRILL" "$ARCHIVE"
```

**Stop if any command fails.** Quiesce writers during the drill and confirm the
archive exists and the backup utility reported success before continuing.
The next command intentionally drops the fact only in a database named
`campus_s3_drill_*`, and it also requires the explicit confirmation flag.

```bash
psql -X -d "$DRILL" -v ON_ERROR_STOP=1 -v confirm_drill=YES -f sql/08_ops/drill_drop_fact.sql
bash sql/08_ops/restore.sh "$ARCHIVE" "$RESTORED"
psql -X -d "$RESTORED" -v ON_ERROR_STOP=1 -f sql/08_ops/verify_recovery.sql
psql -X -U campus_mgr_bks_main -d "$RESTORED" -v ON_ERROR_STOP=1 -f sql/07_security/02_verify_branch_security.sql
psql -X -U campus_mgr_cnt_tyk -d "$RESTORED" -v ON_ERROR_STOP=1 -f sql/07_security/02_verify_branch_security.sql
```

Verify that the owner fingerprint, **9,359 facts**, **₱1,541,594.50 net sales**,
summary and policy match the pre-backup results. Managers should still see
only their assigned branches (**1,915** and **2,835** rows). Leave the damaged
copy isolated. If the restore fails, retain the dump, inspect the error, and
retry with a new target name. Do not switch consumers until checks pass.

## What the backup can and cannot restore

The destructive test removed the fact, the governed metric view, the monthly
view, the materialized summary, and the fact's RLS policy and grants. A full
logical restore brought them back, including mapping rows. No objects needed
manual reconstruction on the same cluster.

A database dump does **not** contain cluster-wide login roles, passwords,
`pg_hba.conf`, or server configuration. For a new cluster, connect as an admin
and run `sql/07_security/00_branch_manager_roles.sql` in `postgres` **before**
restoring. Use the target warehouse owner/admin to run the restore; `--no-owner`
uses that restoring identity for ownership while restoring the object's ACLs.
Configure manager authentication securely for the target server (for password
logins use `\password` interactively). The local trust-auth Docker setup is only
for the isolated lab; do not copy it to a shared server.

The recorded commands, timings and verification are in
[`evidence/session3_02_recovery.txt`](../../evidence/session3_02_recovery.txt).
