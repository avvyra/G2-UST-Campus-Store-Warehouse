-- SESSION 1, task 6: Data-quality tests
-- This file runs completeness, validity, uniqueness, and consistency tests.
-- Each failing row is recorded in rej.rejected_rows. One result row per test is
-- appended to audit.test_results, including the test time, failure count, and
-- pass/fail status. A visible warning and an audit.alert row are created if a
-- test fails. Freshness is tested separately in 03_freshness_alert.sql.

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

CREATE TEMP TABLE session1_dq_failures (
    test_name text NOT NULL,
    test_category text NOT NULL,
    source_table text NOT NULL,
    source_row_key text,
    reason text NOT NULL,
    raw_row jsonb
) ON COMMIT DROP;

INSERT INTO session1_dq_failures (
    test_name,
    test_category,
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'sales_required_fields',
    'completeness',
    'int.int_sales',
    concat(s.receipt_no, '|', s.line_no),
    'A required sales field is NULL',
    to_jsonb(s)
FROM int.int_sales s
WHERE s.receipt_no IS NULL
   OR s.line_no IS NULL
   OR s.sold_at IS NULL
   OR s.branch_code IS NULL
   OR s.product_code IS NULL
   OR s.txn_type IS NULL
   OR s.quantity IS NULL
   OR s.unit_price IS NULL
   OR s.discount_amount IS NULL
   OR s.line_amount IS NULL
   OR s.source_updated_at IS NULL

UNION ALL

SELECT
    'sales_value_ranges_and_amounts',
    'validity',
    'int.int_sales',
    concat(s.receipt_no, '|', s.line_no),
    concat_ws(
        '; ',
        CASE
            WHEN s.txn_type NOT IN ('SALE', 'REFUND')
            THEN 'txn_type is invalid'
        END,
        CASE
            WHEN s.quantity <= 0 THEN 'quantity must be positive'
        END,
        CASE
            WHEN s.unit_price <= 0 THEN 'unit_price must be positive'
        END,
        CASE
            WHEN s.discount_amount < 0 THEN 'discount_amount is negative'
        END,
        CASE
            WHEN s.line_amount <= 0 THEN 'line_amount must be positive'
        END,
        CASE
            WHEN abs(
                s.line_amount
                - (s.quantity * s.unit_price - s.discount_amount)
            ) > 0.01
            THEN 'line_amount does not match quantity, price, and discount'
        END,
        CASE
            WHEN s.payment_method IS NOT NULL
             AND s.payment_method NOT IN ('CASH', 'GCASH', 'CARD')
            THEN 'payment_method is invalid'
        END
    ),
    to_jsonb(s)
FROM int.int_sales s
WHERE s.txn_type NOT IN ('SALE', 'REFUND')
   OR s.quantity <= 0
   OR s.unit_price <= 0
   OR s.discount_amount < 0
   OR s.line_amount <= 0
   OR abs(
       s.line_amount
       - (s.quantity * s.unit_price - s.discount_amount)
   ) > 0.01
   OR (
       s.payment_method IS NOT NULL
       AND s.payment_method NOT IN ('CASH', 'GCASH', 'CARD')
   )

UNION ALL

SELECT
    'sales_receipt_line_grain',
    'uniqueness',
    'mart.fct_sales',
    concat(f.receipt_no, '|', f.line_no),
    format(
        'Receipt line appears %s times; expected exactly once',
        count(*)
    ),
    jsonb_build_object(
        'receipt_no', f.receipt_no,
        'line_no', f.line_no,
        'duplicate_count', count(*)
    )
FROM mart.fct_sales f
GROUP BY f.receipt_no, f.line_no
HAVING count(*) > 1

UNION ALL

SELECT
    'fact_dimension_key_consistency',
    'consistency',
    'mart.fct_sales',
    concat(f.receipt_no, '|', f.line_no),
    'Fact row does not match its cleaned sale or dimension lookup',
    jsonb_build_object(
        'fact_row', to_jsonb(f),
        'clean_sales_row', to_jsonb(s)
    )
FROM mart.fct_sales f
LEFT JOIN int.int_sales s
    ON s.receipt_no = f.receipt_no
   AND s.line_no = f.line_no
LEFT JOIN shared.dim_date d
    ON d.date_key = f.date_key
LEFT JOIN mart.dim_branch b
    ON b.branch_key = f.branch_key
LEFT JOIN mart.dim_product p
    ON p.product_key = f.product_key
LEFT JOIN mart.dim_customer c
    ON c.customer_id = s.customer_id
WHERE s.receipt_no IS NULL
   OR d.full_date IS DISTINCT FROM s.sold_at::date
   OR f.term_key IS DISTINCT FROM d.term_key
   OR b.branch_code IS DISTINCT FROM s.branch_code
   OR p.product_code IS DISTINCT FROM s.product_code
   OR s.sold_at < p.valid_from
   OR s.sold_at >= p.valid_to
   OR f.customer_key IS DISTINCT FROM coalesce(c.customer_key, -1);

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'quality_test',
    concat(test_name, '|', source_row_key),
    concat(test_name, ': ', reason),
    raw_row
FROM session1_dq_failures;

WITH test_definitions (test_name, test_category) AS (
    VALUES
        ('sales_required_fields', 'completeness'),
        ('sales_value_ranges_and_amounts', 'validity'),
        ('sales_receipt_line_grain', 'uniqueness'),
        ('fact_dimension_key_consistency', 'consistency')
),
failure_counts AS (
    SELECT
        test_name,
        count(*) AS failed_rows
    FROM session1_dq_failures
    GROUP BY test_name
)
INSERT INTO audit.test_results (
    test_name,
    test_category,
    tested_at,
    failed_rows,
    passed
)
SELECT
    d.test_name,
    d.test_category,
    r.tested_at,
    coalesce(f.failed_rows, 0),
    coalesce(f.failed_rows, 0) = 0
FROM test_definitions d
CROSS JOIN session1_test_run r
LEFT JOIN failure_counts f
    ON f.test_name = d.test_name;

INSERT INTO audit.alert (
    alert_type,
    severity,
    message
)
SELECT
    'DATA_QUALITY_FAILURE',
    'WARNING',
    format(
        'Session 1 test %s failed with %s failing row(s)',
        test_name,
        failed_rows
    )
FROM audit.test_results tr
JOIN session1_test_run r
    ON r.tested_at = tr.tested_at
WHERE NOT tr.passed;

DO $$
DECLARE
    failed_test_count bigint;
BEGIN
    SELECT count(*)
    INTO failed_test_count
    FROM audit.test_results tr
    JOIN session1_test_run r
        ON r.tested_at = tr.tested_at
    WHERE NOT tr.passed;

    IF failed_test_count > 0 THEN
        RAISE WARNING
            'Session 1 data-quality alert: % test(s) failed. See audit.test_results, audit.alert, and rej.rejected_rows.',
            failed_test_count;
    END IF;
END
$$;

COMMIT;

-- Verification queries:
-- Checks the latest completeness, validity, uniqueness, and consistency
-- results. The reject and alert queries help review any issues found by
-- these tests or by the freshness check.
/*
SELECT DISTINCT ON (test_name)
    test_name,
    test_category,
    tested_at,
    failed_rows,
    passed
FROM audit.test_results
WHERE test_category IN (
    'completeness',
    'validity',
    'uniqueness',
    'consistency'
)
ORDER BY test_name, tested_at DESC;

SELECT source_table, source_row_key, reason, raw_row, rejected_at
FROM rej.rejected_rows
WHERE source_table = 'quality_test'
ORDER BY rejected_at DESC, source_row_key;

SELECT alert_type, severity, message, created_at
FROM audit.alert
ORDER BY created_at DESC;
*/