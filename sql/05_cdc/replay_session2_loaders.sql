-- Optional same-database replay after the complete Session 2 run. The fact,
-- price-history and void-key digests must be identical before and after.
-- Deliberately do not run a numbered source file here.
\set ON_ERROR_STOP on
\pset pager off
\echo === Before replaying loaders only ===
\ir verify_session2.sql
\ir 02_change_log_load.sql
\ir 03_scd2_product_price.sql
\ir 04_late_data_and_new_column.sql
\ir 05_rerun_and_backfill.sql
\echo === After replaying loaders only ===
\ir verify_session2.sql
