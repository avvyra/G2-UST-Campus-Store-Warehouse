-- Same Q4a SQL before/after, with only the underlying aggregate replaced.
-- Refresh the materialized summary after facts change; routine Q4a is live.
\set ON_ERROR_STOP on
\pset pager off
ANALYZE mart.fct_sales;
ANALYZE shared.dim_date;
ANALYZE mart.dim_branch;
ANALYZE shared.dim_term;
\echo === BEFORE: Q4a on the live view, aggregating receipt lines ===
\set month_input mart.v_branch_month_term_sales
\set plan_prefix 'EXPLAIN (ANALYZE, BUFFERS)'
\ir _q4_monthly.sql

CREATE MATERIALIZED VIEW IF NOT EXISTS mart.mv_branch_month_term_sales AS
SELECT * FROM mart.v_branch_month_term_sales WITH NO DATA;
REFRESH MATERIALIZED VIEW mart.mv_branch_month_term_sales;
ANALYZE mart.mv_branch_month_term_sales;
\echo === AFTER: same Q4a query on the refreshed branch-month-term summary ===
\set month_input mart.mv_branch_month_term_sales
\set plan_prefix 'EXPLAIN (ANALYZE, BUFFERS)'
\ir _q4_monthly.sql

\echo === Validate live and materialized inputs are identical ===
WITH different AS (
    (SELECT * FROM mart.v_branch_month_term_sales EXCEPT ALL SELECT * FROM mart.mv_branch_month_term_sales)
    UNION ALL
    (SELECT * FROM mart.mv_branch_month_term_sales EXCEPT ALL SELECT * FROM mart.v_branch_month_term_sales)
)
SELECT count(*) AS mismatched_summary_rows FROM different;
