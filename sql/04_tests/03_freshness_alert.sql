-- SESSION 1, task 6: Freshness test and alert
-- A branch is stale when its newest sale is more than 2 days before the
-- Session 1 load date: 2026-05-01. This intentionally uses the fixed load
-- date, not today's date.
--
-- Stale branches are recorded in rej.rejected_rows and audit.alert. The
-- result of the freshness test is saved in audit.test_results. A warning
-- names any stale branch and the number of days since its latest sale.

\set ON_ERROR_STOP on

BEGIN;

CREATE TABLE IF NOT EXISTS rej.rejected_rows (
    reject_key bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_table text NOT NULL,
    source_row_key text,
    reason text NOT NULL,
    raw_row jsonb,
    rejected_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS audit.test_results (
    test_result_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    test_name text NOT NULL,
    test_category text NOT NULL,
    tested_at timestamptz NOT NULL,
    failed_rows bigint NOT NULL,
    passed boolean NOT NULL
);

CREATE TABLE IF NOT EXISTS audit.alert (
    alert_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    alert_type text NOT NULL,
    severity text NOT NULL,
    message text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TEMP TABLE session1_test_run (
    tested_at timestamptz NOT NULL
) ON COMMIT DROP;

INSERT INTO session1_test_run (tested_at)
VALUES (transaction_timestamp());

CREATE TEMP TABLE session1_branch_freshness
ON COMMIT DROP
AS
WITH latest_sales AS (
    SELECT
        b.branch_code,
        b.branch_name,
        max(s.sold_at::date) AS latest_sale_date
    FROM mart.dim_branch b
    LEFT JOIN int.int_sales s
        ON s.branch_code = b.branch_code
    GROUP BY b.branch_code, b.branch_name
)
SELECT
    branch_code,
    branch_name,
    latest_sale_date,
    CASE
        WHEN latest_sale_date IS NULL THEN NULL
        ELSE DATE '2026-05-01' - latest_sale_date
    END AS days_since_latest_sale,
    (
        latest_sale_date IS NULL
        OR DATE '2026-05-01' - latest_sale_date > 2
    ) AS is_stale
FROM latest_sales;

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'quality_test',
    branch_code,
    CASE
        WHEN latest_sale_date IS NULL THEN
            format(
                'branch_sales_freshness: branch %s has no sales as of 2026-05-01',
                branch_code
            )
        ELSE
            format(
                'branch_sales_freshness: branch %s is stale; latest sale was %s (%s days before 2026-05-01)',
                branch_code,
                latest_sale_date,
                days_since_latest_sale
            )
    END,
    jsonb_build_object(
        'branch_code', branch_code,
        'branch_name', branch_name,
        'latest_sale_date', latest_sale_date,
        'load_date', DATE '2026-05-01',
        'days_since_latest_sale', days_since_latest_sale,
        'is_stale', is_stale
    )
FROM session1_branch_freshness
WHERE is_stale;

INSERT INTO audit.test_results (
    test_name,
    test_category,
    tested_at,
    failed_rows,
    passed
)
SELECT
    'branch_sales_freshness',
    'freshness',
    r.tested_at,
    count(*) FILTER (WHERE f.is_stale),
    count(*) FILTER (WHERE f.is_stale) = 0
FROM session1_branch_freshness f
CROSS JOIN session1_test_run r
GROUP BY r.tested_at;

INSERT INTO audit.alert (
    alert_type,
    severity,
    message
)
SELECT
    'FRESHNESS_FAILURE',
    'WARNING',
    format(
        'Stale branch sales as of 2026-05-01: %s',
        string_agg(
            CASE
                WHEN latest_sale_date IS NULL THEN
                    format('%s (no sales)', branch_code)
                ELSE
                    format(
                        '%s (%s days since latest sale)',
                        branch_code,
                        days_since_latest_sale
                    )
            END,
            ', '
            ORDER BY branch_code
        )
    )
FROM session1_branch_freshness
WHERE is_stale
HAVING count(*) > 0;

DO $$
DECLARE
    stale_branches text;
BEGIN
    SELECT string_agg(
        CASE
            WHEN latest_sale_date IS NULL THEN
                format('%s (no sales)', branch_code)
            ELSE
                format('%s (%s days)', branch_code, days_since_latest_sale)
        END,
        ', '
        ORDER BY branch_code
    )
    INTO stale_branches
    FROM session1_branch_freshness
    WHERE is_stale;

    IF stale_branches IS NOT NULL THEN
        RAISE WARNING
            'Freshness alert: stale branch sales as of 2026-05-01: %',
            stale_branches;
    END IF;
END
$$;

COMMIT;

-- Verification queries:
-- Compares the latest sale date for each branch with the fixed Session 1 load date.
-- BKS-QPAV is flagged because its latest sale was 7 days before that date;
-- the other branches are within the two-day limit.
/*
SELECT
    b.branch_code,
    b.branch_name,
    max(s.sold_at::date) AS latest_sale_date,
    CASE
        WHEN max(s.sold_at::date) IS NULL THEN NULL
        ELSE DATE '2026-05-01' - max(s.sold_at::date)
    END AS days_since_latest_sale,
    (
        max(s.sold_at::date) IS NULL
        OR DATE '2026-05-01' - max(s.sold_at::date) > 2
    ) AS is_stale
FROM mart.dim_branch b
LEFT JOIN int.int_sales s
    ON s.branch_code = b.branch_code
GROUP BY b.branch_code, b.branch_name
ORDER BY b.branch_code;

SELECT DISTINCT ON (test_name)
    test_name,
    test_category,
    tested_at,
    failed_rows,
    passed
FROM audit.test_results
WHERE test_category = 'freshness'
ORDER BY test_name, tested_at DESC;

SELECT source_table, source_row_key, reason, raw_row, rejected_at
FROM rej.rejected_rows
WHERE source_table = 'quality_test'
  AND reason LIKE 'branch_sales_freshness:%'
ORDER BY rejected_at DESC, source_row_key;

SELECT alert_type, severity, message, created_at
FROM audit.alert
ORDER BY created_at DESC;
*/