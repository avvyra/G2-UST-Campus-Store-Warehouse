-- SESSION 1, task 3: Load the dimensions FIRST
-- This script loads shared term/date dimensions and mart branch/product/customer
-- dimensions. It creates warehouse surrogate keys; source codes remain attributes.
-- The special term_key -1 and customer_key -1 rows provide safe lookups for sales
-- that do not belong to a term or do not have a known registered customer.
-- Product valid_from comes from the source updated_at timestamp, so a sale can be
-- matched to the product price period that was in effect when the sale occurred.

\set ON_ERROR_STOP on

BEGIN;

INSERT INTO shared.dim_term (
    term_key,
    term_code,
    academic_year,
    term_name,
    start_date,
    end_date
)
VALUES (
    -1,
    'NO_TERM',
    'N/A',
    'No term',
    NULL,
    NULL
)
ON CONFLICT (term_key) DO UPDATE
SET term_code = EXCLUDED.term_code,
    academic_year = EXCLUDED.academic_year,
    term_name = EXCLUDED.term_name,
    start_date = EXCLUDED.start_date,
    end_date = EXCLUDED.end_date;

WITH calendar AS (
    SELECT
        btrim(term_code) AS term_code,
        btrim(academic_year) AS academic_year,
        btrim(term_name) AS term_name,
        nullif(btrim(start_date), '')::date AS start_date,
        nullif(btrim(end_date), '')::date AS end_date
    FROM stg.stg_academic_calendar
)
INSERT INTO shared.dim_term (
    term_key,
    term_code,
    academic_year,
    term_name,
    start_date,
    end_date
)
SELECT
    replace(term_code, '-', '')::integer,
    term_code,
    academic_year,
    term_name,
    start_date,
    end_date
FROM calendar
ON CONFLICT (term_key) DO UPDATE
SET term_code = EXCLUDED.term_code,
    academic_year = EXCLUDED.academic_year,
    term_name = EXCLUDED.term_name,
    start_date = EXCLUDED.start_date,
    end_date = EXCLUDED.end_date;

WITH calendar AS (
    SELECT
        nullif(btrim(start_date), '')::date AS start_date,
        nullif(btrim(end_date), '')::date AS end_date,
        nullif(btrim(prelim_exam_start), '')::date AS prelim_exam_start,
        nullif(btrim(prelim_exam_end), '')::date AS prelim_exam_end,
        nullif(btrim(final_exam_start), '')::date AS final_exam_start,
        nullif(btrim(final_exam_end), '')::date AS final_exam_end
    FROM stg.stg_academic_calendar
),
days AS (
    SELECT generated_day::date AS full_date
    FROM generate_series(
        DATE '2025-08-01',
        DATE '2026-07-31',
        INTERVAL '1 day'
    ) AS generated_day
),
date_rows AS (
    SELECT
        d.full_date,
        coalesce(t.term_key, -1) AS term_key,
        EXISTS (
            SELECT 1
            FROM calendar c
            WHERE (
                c.prelim_exam_start IS NOT NULL
                AND c.prelim_exam_end IS NOT NULL
                AND d.full_date BETWEEN c.prelim_exam_start AND c.prelim_exam_end
            )
            OR (
                c.final_exam_start IS NOT NULL
                AND c.final_exam_end IS NOT NULL
                AND d.full_date BETWEEN c.final_exam_start AND c.final_exam_end
            )
        ) AS is_exam_week
    FROM days d
    LEFT JOIN shared.dim_term t
        ON t.term_key <> -1
       AND d.full_date BETWEEN t.start_date AND t.end_date
)
INSERT INTO shared.dim_date (
    date_key,
    full_date,
    day_name,
    day_of_week,
    week_of_year,
    month_no,
    month_name,
    year_month,
    quarter_no,
    year_no,
    is_weekend,
    is_exam_week,
    term_key
)
SELECT
    to_char(full_date, 'YYYYMMDD')::integer,
    full_date,
    to_char(full_date, 'FMDay'),
    extract(ISODOW FROM full_date)::smallint,
    extract(WEEK FROM full_date)::smallint,
    extract(MONTH FROM full_date)::smallint,
    to_char(full_date, 'FMMonth'),
    to_char(full_date, 'YYYY-MM'),
    extract(QUARTER FROM full_date)::smallint,
    extract(YEAR FROM full_date)::smallint,
    extract(ISODOW FROM full_date) IN (6, 7),
    is_exam_week,
    term_key
FROM date_rows
ON CONFLICT (date_key) DO UPDATE
SET full_date = EXCLUDED.full_date,
    day_name = EXCLUDED.day_name,
    day_of_week = EXCLUDED.day_of_week,
    week_of_year = EXCLUDED.week_of_year,
    month_no = EXCLUDED.month_no,
    month_name = EXCLUDED.month_name,
    year_month = EXCLUDED.year_month,
    quarter_no = EXCLUDED.quarter_no,
    year_no = EXCLUDED.year_no,
    is_weekend = EXCLUDED.is_weekend,
    is_exam_week = EXCLUDED.is_exam_week,
    term_key = EXCLUDED.term_key;

INSERT INTO mart.dim_branch (
    branch_code,
    branch_name,
    branch_type,
    building
)
SELECT
    branch_code,
    branch_name,
    branch_type,
    building
FROM int.int_branches
ON CONFLICT (branch_code) DO UPDATE
SET branch_name = EXCLUDED.branch_name,
    branch_type = EXCLUDED.branch_type,
    building = EXCLUDED.building;

INSERT INTO mart.dim_product (
    product_code,
    product_name,
    category,
    unit_price,
    valid_from,
    valid_to,
    is_current
)
SELECT
    product_code,
    product_name,
    category,
    unit_price,
    source_updated_at,
    TIMESTAMP '9999-12-31',
    true
FROM int.int_products
ON CONFLICT (product_code, valid_from) DO UPDATE
SET product_name = EXCLUDED.product_name,
    category = EXCLUDED.category,
    unit_price = EXCLUDED.unit_price,
    valid_to = EXCLUDED.valid_to,
    is_current = EXCLUDED.is_current;

INSERT INTO mart.dim_customer (
    customer_key,
    customer_id,
    customer_type,
    student_id,
    staff_no
)
VALUES (
    -1,
    'UNKNOWN',
    'UNKNOWN',
    NULL,
    NULL
)
ON CONFLICT DO NOTHING;

INSERT INTO mart.dim_customer (
    customer_id,
    customer_type,
    student_id,
    staff_no
)
SELECT
    customer_id,
    customer_type,
    CASE
        WHEN customer_type = 'STUDENT' THEN id_number
        ELSE NULL
    END,
    CASE
        WHEN customer_type = 'STAFF' THEN id_number
        ELSE NULL
    END
FROM int.int_customers
ON CONFLICT (customer_id) DO UPDATE
SET customer_type = EXCLUDED.customer_type,
    student_id = EXCLUDED.student_id,
    staff_no = EXCLUDED.staff_no;

COMMIT;

-- Verification queries:
-- Checks the dimension row counts and looked at sample records to make
-- sure the loads populated the expected values. Also checks the calendar
-- rows marked as exam weeks.
/*
SELECT 'shared.dim_term' AS dimension_name, count(*) AS row_count
FROM shared.dim_term
UNION ALL
SELECT 'shared.dim_date', count(*)
FROM shared.dim_date
UNION ALL
SELECT 'mart.dim_branch', count(*)
FROM mart.dim_branch
UNION ALL
SELECT 'mart.dim_product', count(*)
FROM mart.dim_product
UNION ALL
SELECT 'mart.dim_customer', count(*)
FROM mart.dim_customer
ORDER BY dimension_name;

SELECT *
FROM shared.dim_term
ORDER BY term_key;

SELECT *
FROM shared.dim_date
ORDER BY full_date
LIMIT 5;

SELECT *
FROM mart.dim_branch
ORDER BY branch_code
LIMIT 5;

SELECT *
FROM mart.dim_product
ORDER BY product_code
LIMIT 5;

SELECT *
FROM mart.dim_customer
ORDER BY customer_key
LIMIT 5;

SELECT date_key, full_date, term_key, is_exam_week
FROM shared.dim_date
WHERE is_exam_week
ORDER BY full_date
LIMIT 10;
*/
