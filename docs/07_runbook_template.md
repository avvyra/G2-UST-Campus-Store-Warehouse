# Campus Store warehouse — one-page runbook

**Platform:** PostgreSQL 16 · **Repo:** `avvyra/G2-UST-Campus-Store-Warehouse`

**Owners:** ETL Engineer — loads; Data Steward — rejects, tests and access;
Performance Tuner — backup/restore; Data Architect — schema changes;
Query Analyst — metric and reports.

Run from the repo root in Git Bash. Set `$DB` to the warehouse, `$ARCHIVE` to
an unused `.dump` path **outside Git**, and `$RESTORED` to a new database name.
For the lab container, use `PGHOST=127.0.0.1`, `PGPORT=55432`, `PGUSER=postgres`
for `psql`, and `PG_TOOL_CONTAINER=campus-session1-pg16` for the backup wrappers.
Use approved credentials on a non-lab server.

| Situation | Action and success check |
|---|---|
| **1. First load** | Run `createdb "$DB"`. Then run `sql/05_cdc/run_session2_cdc.sql` → `sql/06_analytics/performance_q4.sql` → `sql/07_security/01_row_level_security.sql` using `psql -X -v ON_ERROR_STOP=1 -d "$DB" -f <file>`. Timed lab build: **5.894 s** after database creation. Verify **9,359** facts and **₱1,541,594.50** net sales with `sql/08_ops/verify_recovery.sql`. |
| **2. New data** | Follow the source → loader order in `docs/08_session2_run_order.md`. Apply each numbered file once per database. Review `audit.watermark_sales_batches`, `audit.sales_log_batches`, `audit.load_watermarks` and `audit.sales_log_checkpoint` before approving the load. Refresh the Q4 summary via `performance_q4.sql` after facts change if the summary is used. |
| **3. Replay / backfill** | Run `sql/05_cdc/replay_session2_loaders.sql` **without** reapplying source files. For March 17, apply source file 06 once, then use `05_rerun_and_backfill.sql`; verify no other day changes. Use a new DB for a whole-pipeline rebuild. |
| **4. Back up** | Quiesce warehouse writers. Run `bash sql/08_ops/backup.sh "$DB" "$ARCHIVE"` before a change and after each verified lab load. Retain the previous archive. The measured archive was **848,128 bytes**; dump **1.160 s**. |
| **5. Restore** | Run `bash sql/08_ops/restore.sh "$ARCHIVE" "$RESTORED"` with a new plain database name (**1.394 s** in the drill). On a new cluster, bootstrap login roles first. Run `verify_recovery.sql` and reconnect as both managers before switching consumers. Do not restore over the damaged database. See `sql/08_ops/backup_and_restore.md`. |
| **6. Failure / stale feed** | Stop the next batch and preserve the logs. The Steward checks `rej.rejected_rows`, `rej.watermark_sales`, `audit.test_results` and `audit.alert`. Compare each branch's last sale with the agreed load date; flag more than two days behind. Notify the ETL Engineer and source contact, or the Architect for schema drift. Resume only after reconciling changes and retesting. Never force the checkpoint forward. |
