-- Reproduce Session 2 evidence item 2.1 in a NEW database. This runner applies
-- source 01 then source 02 once. It does not apply source files 03 through 06.
\set ON_ERROR_STOP on
\pset pager off

DO $$
BEGIN
    IF to_regnamespace('src') IS NOT NULL OR to_regnamespace('mart') IS NOT NULL
       OR to_regnamespace('audit') IS NOT NULL THEN
        RAISE EXCEPTION 'This demo requires a new, empty database. No source files were run.';
    END IF;
END $$;

\ir ../../source/01_campus_store_source.sql
\ir ../00_setup/01_schemas.sql
\ir ../00_setup/02_star_schema.sql
\ir ../01_staging/01_stage_source.sql
\ir ../02_intermediate/01_clean_sales.sql
\ir ../02_intermediate/02_clean_dimensions.sql
\ir ../02_intermediate/03_clean_enrollment.sql
\ir ../03_marts/01_load_dimensions.sql
\ir ../03_marts/03_shared_dimensions.sql
\ir ../03_marts/02_load_fct_sales.sql
\ir ../04_tests/02_audit_totals.sql

\echo === Before file 02: record the watermark and one corrected line ===
SELECT load_name, watermark_at FROM audit.load_watermarks WHERE load_name = 'session1_initial_load';
SELECT sales_key, receipt_no, line_no, quantity, line_amount, source_updated_at
FROM mart.fct_sales WHERE receipt_no = 'CNT-TYK-20260427-0006' AND line_no = 1;

\ir ../../source/02_source_changes_to_may07.sql
\echo === First CDC run ===
\ir 01_watermark_load.sql

\echo === After file 02: same key, new value, and the rejected source row ===
SELECT sales_key, receipt_no, line_no, quantity, line_amount, source_updated_at
FROM mart.fct_sales WHERE receipt_no = 'CNT-TYK-20260427-0006' AND line_no = 1;
SELECT batch_id, raw_row ->> 'receipt_no' AS receipt_no, raw_row ->> 'line_no' AS line_no, reason
FROM rej.watermark_sales ORDER BY reject_id;

\echo === Rerun the CDC loader only, not source file 02 ===
\ir 01_watermark_load.sql

\echo === Reconciliation differences: all zero ===
SELECT batch_id,
       rows_read - inserted_rows - updated_rows - rejected_rows - exact_duplicates - older_versions AS unexplained_source_rows,
       facts_after - facts_before - inserted_rows AS unexplained_fact_rows,
       pesos_after - pesos_before - inserted_pesos - correction_delta_pesos AS unexplained_pesos
FROM audit.watermark_sales_batches ORDER BY batch_id;
