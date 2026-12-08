-- SESSION 1, task 3: Surrogate key lookup and fact load
-- Look up all warehouse keys from the cleaned sales rows. Product lookup is
-- time-aware: sold_at must fall inside the product's [valid_from, valid_to) period.
-- A sale with no registered customer maps to customer_key -1. Date, branch, and
-- product lookups must each resolve; if any do not, the script raises an error
-- instead of silently omitting the sale.
-- The unique receipt_no + line_no grain and ON CONFLICT update make this load
-- safe to rerun without adding duplicate fact rows.

\set ON_ERROR_STOP on

BEGIN;

CREATE TEMP TABLE session1_sales_key_lookup
ON COMMIT DROP
AS
SELECT
    s.receipt_no,
    s.line_no,
    s.sold_at,
    s.branch_code,
    s.product_code,
    s.customer_id,
    s.txn_type,
    s.quantity,
    s.unit_price,
    s.discount_amount,
    s.line_amount,
    s.payment_method,
    s.source_updated_at,
    d.date_key,
    d.term_key,
    b.branch_key,
    p.product_key,
    coalesce(c.customer_key, -1) AS customer_key,
    p.product_match_count
FROM int.int_sales s
LEFT JOIN shared.dim_date d
    ON d.full_date = s.sold_at::date
LEFT JOIN mart.dim_branch b
    ON b.branch_code = s.branch_code
LEFT JOIN LATERAL (
    SELECT
        count(*)::integer AS product_match_count,
        min(dp.product_key) AS product_key
    FROM mart.dim_product dp
    WHERE dp.product_code = s.product_code
      AND s.sold_at >= dp.valid_from
      AND s.sold_at < dp.valid_to
) p ON true
LEFT JOIN mart.dim_customer c
    ON c.customer_id = s.customer_id;

DO $$
DECLARE
    source_rows bigint;
    lookup_rows bigint;
    missing_dates bigint;
    missing_branches bigint;
    invalid_product_lookups bigint;
BEGIN
    SELECT count(*)
    INTO source_rows
    FROM int.int_sales;

    SELECT
        count(*),
        count(*) FILTER (WHERE date_key IS NULL),
        count(*) FILTER (WHERE branch_key IS NULL),
        count(*) FILTER (
            WHERE product_match_count <> 1 OR product_key IS NULL
        )
    INTO
        lookup_rows,
        missing_dates,
        missing_branches,
        invalid_product_lookups
    FROM session1_sales_key_lookup;

    IF source_rows <> lookup_rows
       OR missing_dates > 0
       OR missing_branches > 0
       OR invalid_product_lookups > 0
    THEN
        RAISE EXCEPTION
            'Fact lookup failed: source rows=%, lookup rows=%, missing dates=%, missing branches=%, product lookups not exactly one=%',
            source_rows,
            lookup_rows,
            missing_dates,
            missing_branches,
            invalid_product_lookups;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM mart.dim_customer
        WHERE customer_key = -1
          AND customer_type = 'UNKNOWN'
    )
    THEN
        RAISE EXCEPTION
            'Required unknown customer row (customer_key = -1) is missing';
    END IF;
END
$$;

INSERT INTO mart.fct_sales (
    receipt_no,
    line_no,
    date_key,
    term_key,
    branch_key,
    product_key,
    customer_key,
    txn_type,
    payment_method,
    quantity,
    unit_price,
    discount_amount,
    line_amount,
    sold_at,
    source_updated_at
)
SELECT
    receipt_no,
    line_no,
    date_key,
    term_key,
    branch_key,
    product_key,
    customer_key,
    txn_type,
    payment_method,
    quantity,
    unit_price,
    discount_amount,
    line_amount,
    sold_at,
    source_updated_at
FROM session1_sales_key_lookup
ON CONFLICT (receipt_no, line_no) DO UPDATE
SET date_key = EXCLUDED.date_key,
    term_key = EXCLUDED.term_key,
    branch_key = EXCLUDED.branch_key,
    product_key = EXCLUDED.product_key,
    customer_key = EXCLUDED.customer_key,
    txn_type = EXCLUDED.txn_type,
    payment_method = EXCLUDED.payment_method,
    quantity = EXCLUDED.quantity,
    unit_price = EXCLUDED.unit_price,
    discount_amount = EXCLUDED.discount_amount,
    line_amount = EXCLUDED.line_amount,
    sold_at = EXCLUDED.sold_at,
    source_updated_at = EXCLUDED.source_updated_at;

COMMIT;

-- Verification queries:
-- Compares the fact row count with the cleaned sales count and checks that
-- each sale points to the right date, branch, product, and customer. The plan
-- query below uses the same lookup, including its LEFT JOIN LATERAL.
/*
SELECT
    (SELECT count(*) FROM int.int_sales) AS clean_sales_rows,
    (SELECT count(*) FROM mart.fct_sales) AS fact_rows;

SELECT count(*) AS missing_or_wrong_key_rows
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

EXPLAIN (ANALYZE, BUFFERS)
SELECT
    s.receipt_no,
    s.line_no,
    s.sold_at,
    s.branch_code,
    s.product_code,
    s.customer_id,
    s.txn_type,
    s.quantity,
    s.unit_price,
    s.discount_amount,
    s.line_amount,
    s.payment_method,
    s.source_updated_at,
    d.date_key,
    d.term_key,
    b.branch_key,
    p.product_key,
    coalesce(c.customer_key, -1) AS customer_key,
    p.product_match_count
FROM int.int_sales s
LEFT JOIN shared.dim_date d
    ON d.full_date = s.sold_at::date
LEFT JOIN mart.dim_branch b
    ON b.branch_code = s.branch_code
LEFT JOIN LATERAL (
    SELECT
        count(*)::integer AS product_match_count,
        min(dp.product_key) AS product_key
    FROM mart.dim_product dp
    WHERE dp.product_code = s.product_code
      AND s.sold_at >= dp.valid_from
      AND s.sold_at < dp.valid_to
) p ON true
LEFT JOIN mart.dim_customer c
    ON c.customer_id = s.customer_id;
*/
