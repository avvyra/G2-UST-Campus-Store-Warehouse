-- SESSION 1, task 1: Staging                                   Lead: ETL Engineer
-- Copy every src table into a stg_ table WITHOUT changing it (same columns, all text).
-- Add only load details if you want them (batch id, loaded_at).
-- Save your starting watermark here: the largest src.sales.updated_at you staged.
--
-- Evidence: row counts of src.* next to stg.* (they must be equal).

-- Copy the source tables into staging without transforming the values.
\set ON_ERROR_STOP on

BEGIN;

CREATE TABLE IF NOT EXISTS stg.stg_branches (
    branch_code text,
    branch_name text,
    branch_type text,
    building text,
    opened_on text
);

CREATE TABLE IF NOT EXISTS stg.stg_products (
    product_code text,
    product_name text,
    category text,
    unit_price text,
    is_active text,
    updated_at text
);

CREATE TABLE IF NOT EXISTS stg.stg_customers (
    customer_id text,
    customer_type text,
    id_number text,
    full_name text,
    registered_on text
);

CREATE TABLE IF NOT EXISTS stg.stg_academic_calendar (
    term_code text,
    academic_year text,
    term_name text,
    start_date text,
    end_date text,
    prelim_exam_start text,
    prelim_exam_end text,
    final_exam_start text,
    final_exam_end text
);

CREATE TABLE IF NOT EXISTS stg.stg_sales (
    receipt_no text,
    line_no text,
    sold_at text,
    branch_code text,
    product_code text,
    customer_id text,
    txn_type text,
    quantity text,
    unit_price text,
    discount text,
    line_total text,
    payment_method text,
    updated_at text
);

CREATE TABLE IF NOT EXISTS stg.stg_enroll_students (
    student_id text,
    full_name text,
    program_code text,
    college text,
    year_level text
);

CREATE TABLE IF NOT EXISTS stg.stg_enroll_courses (
    course_code text,
    course_title text,
    units text,
    college text
);

CREATE TABLE IF NOT EXISTS stg.stg_enroll_enrollments (
    enrollment_id text,
    student_id text,
    course_code text,
    academic_term text,
    enrollment_date text,
    status text
);

CREATE TABLE IF NOT EXISTS audit.load_watermarks (
    load_name text PRIMARY KEY,
    watermark_at timestamp NOT NULL,
    loaded_at timestamptz NOT NULL DEFAULT now()
);

TRUNCATE TABLE
    stg.stg_branches,
    stg.stg_products,
    stg.stg_customers,
    stg.stg_academic_calendar,
    stg.stg_sales,
    stg.stg_enroll_students,
    stg.stg_enroll_courses,
    stg.stg_enroll_enrollments;

INSERT INTO stg.stg_branches
SELECT *
FROM src.branches;

INSERT INTO stg.stg_products
SELECT *
FROM src.products;

INSERT INTO stg.stg_customers
SELECT *
FROM src.customers;

INSERT INTO stg.stg_academic_calendar
SELECT *
FROM src.academic_calendar;

INSERT INTO stg.stg_sales
SELECT *
FROM src.sales;

INSERT INTO stg.stg_enroll_students
SELECT *
FROM src.enroll_students;

INSERT INTO stg.stg_enroll_courses
SELECT *
FROM src.enroll_courses;

INSERT INTO stg.stg_enroll_enrollments
SELECT *
FROM src.enroll_enrollments;

INSERT INTO audit.load_watermarks (load_name, watermark_at)
VALUES (
    'session1_initial_load',
    (SELECT MAX(updated_at::timestamp) FROM src.sales)
)
ON CONFLICT (load_name)
DO UPDATE
SET watermark_at = EXCLUDED.watermark_at,
    loaded_at = now();

COMMIT;

-- Evidence: row counts of src.* next to stg.* (they must be equal).
-- Compares the source and staging row counts to check that the raw data
-- was copied without changing the number of rows. Also checks the saved
-- watermark, which records the latest source update included in this load.
/*
SELECT 'branches' AS table_name,
       (SELECT count(*) FROM src.branches) AS source_rows,
       (SELECT count(*) FROM stg.stg_branches) AS staging_rows
UNION ALL
SELECT 'products',
       (SELECT count(*) FROM src.products),
       (SELECT count(*) FROM stg.stg_products)
UNION ALL
SELECT 'customers',
       (SELECT count(*) FROM src.customers),
       (SELECT count(*) FROM stg.stg_customers)
UNION ALL
SELECT 'academic_calendar',
       (SELECT count(*) FROM src.academic_calendar),
       (SELECT count(*) FROM stg.stg_academic_calendar)
UNION ALL
SELECT 'sales',
       (SELECT count(*) FROM src.sales),
       (SELECT count(*) FROM stg.stg_sales)
UNION ALL
SELECT 'enroll_students',
       (SELECT count(*) FROM src.enroll_students),
       (SELECT count(*) FROM stg.stg_enroll_students)
UNION ALL
SELECT 'enroll_courses',
       (SELECT count(*) FROM src.enroll_courses),
       (SELECT count(*) FROM stg.stg_enroll_courses)
UNION ALL
SELECT 'enroll_enrollments',
       (SELECT count(*) FROM src.enroll_enrollments),
       (SELECT count(*) FROM stg.stg_enroll_enrollments);
*/

--- Watermark checking
/*
SELECT *
FROM audit.load_watermarks
WHERE load_name = 'session1_initial_load';
*/
