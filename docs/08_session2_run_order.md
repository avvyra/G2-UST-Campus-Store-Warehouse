# Session 2: Change handling and analytics

Start from the corrected Session 1 code on Git branch `session2`. Keep the
Session 1 database and evidence unchanged. Use PostgreSQL 16 and a fresh database
for Session 2. Never edit the supplied source files. Apply files 01–06 once and
in order per database. To replay on the same database, run the **loaders only**.
To replay the **whole pipeline from the beginning**, build a second empty database.

## Full run (PowerShell)

Run from the repository root, one line at a time. The examples use the local
PostgreSQL 16 Docker service on port `55432`. If a command fails, stop; don't run
later source files until the failing step is resolved. Use a different database
name if `createdb` reports that the name is taken.

```powershell
$connection = @('-h', '127.0.0.1', '-p', '55432', '-U', 'postgres')
$database = 'campus_store_s2_full'
createdb @connection $database
psql -X @connection -d $database -v ON_ERROR_STOP=1 -f .\sql\05_cdc\run_session2_cdc.sql
psql -X @connection -d $database -v ON_ERROR_STOP=1 -f .\sql\06_analytics\business_questions.sql
psql -X @connection -d $database -v ON_ERROR_STOP=1 -f .\sql\06_analytics\performance_q4.sql
```

The CDC runner refuses to reset an existing warehouse. It includes the file 02
checkpoint and applies files 03–06 only after their predecessors. For only the
first checkpoint, use `sql/05_cdc/run_file02_demo.sql` in a fresh database instead.
Do not run both runners against the same database. In the course kit, the
Session 1 report `sql/04_tests/02_audit_totals.sql` checks the original snapshot;
use the Session 2 audit tables for later batches.

## What each source file does

| Source | Loader and expected checkpoint |
|---|---|
| 02 | `01_watermark_load.sql`: 195 examined = 188 inserts + 5 updates + 1 reject + 1 exact duplicate. Watermark `2026-04-30 16:58:03` → `2026-05-07 17:55:31`. Loader replay writes zero. |
| 03 | `02_change_log_load.sql`: 224 deliveries = 210 inserts + 7 updates + 3 deletes + 4 duplicates. Last LSN `48222510`. The duplicate-delivery count covers the interval above the prior LSN; replay has zero pending deliveries. |
| 04 | `03_scd2_product_price.sql`: three price changes and two new products. Close old intervals, open new intervals, then run the watermark load for 69 new facts. |
| 05 | `04_late_data_and_new_column.sql`: detect `order_channel`, stage 101 rows, and load them by arrival watermark. Two late sales resolve to the old product versions by sale time. |
| 06 | `05_rerun_and_backfill.sql`: fill 14 missing March 17 lines; 27 already exist. Target day moves from 27 to 41 lines and from ₱6,139.00 to ₱6,895.00 in gross fact amounts. Other days remain unchanged; loader replay inserts zero. |

`source/03…` is a log, not a snapshot: its changes are not in `src.sales`.
The log loader is atomic and advances its LSN only when the ledger, tombstones
and fact changes are committed. The file 04 product history is committed before
its separate fact batch. If that fact batch fails, rerun its loader, not source
file 04. The file 06 loader is deliberately fill-only and does not advance either
live checkpoint.

## Prove the full rebuild gives the same result

```powershell
$rebuild = 'campus_store_s2_rebuild'
createdb @connection $rebuild
psql -X @connection -d $rebuild -v ON_ERROR_STOP=1 -f .\sql\05_cdc\run_session2_cdc.sql
psql -X @connection -d $database -f .\sql\05_cdc\verify_session2.sql
psql -X @connection -d $rebuild -f .\sql\05_cdc\verify_session2.sql
```

Compare the final rows. Both builds should have **9,359 facts**, **₱1,541,594.50
net sales**, **45 product versions**, and **three preserved deletes**. The fact,
product-history and void-key digests should match between the databases. The
verification also aborts on resurrected voids or facts outside their linked
product's effective interval. You can also replay the loaders without applying
any source file again:

```powershell
psql -X @connection -d $rebuild -v ON_ERROR_STOP=1 -f .\sql\05_cdc\replay_session2_loaders.sql
```

## Analytics and evidence

- `sql/06_analytics/business_questions.sql` outputs Q1–Q6, both subtotal checks,
  window results, and two queries that agree on the governed net sales total.
- `sql/06_analytics/performance_q4.sql` measures the same Q4a query using the
  live aggregate and then a refreshed materialized summary. It checks that the
  two aggregate inputs are identical. Routine Q4 uses the live view, so it does
  not depend on refreshing a cache after every load.
- The dashboard is **optional** per the course-site update. The two queries
  over `mart.v_net_sales` provide the governed-metric evidence (2.10–2.11).
- See `evidence/session2_00_evidence_index.md` for the checklist map and output
  interpretations, and `docs/03_ADR-001_architecture.md` for the modeling choices.
