-- SESSION 1, task 5: Shared tables
-- Load the five class-standard colleges, the programs represented in the cleaned
-- student extract, and one current shared student row per cleaned student.
-- Students with no program remain in dim_student with a NULL program_key.
-- The enrollment source may not contain every store student; that alone is not
-- an error because older students may still be registered store customers.
-- shared.dim_term is loaded by 01_load_dimensions.sql and is checked here.

\set ON_ERROR_STOP on

BEGIN;

DO $$
BEGIN
    IF EXISTS (
        SELECT program_code
        FROM int.int_enroll_students
        WHERE program_code IS NOT NULL
        GROUP BY program_code
        HAVING count(DISTINCT college_code) > 1
            OR count(*) FILTER (WHERE college_code IS NULL) > 0
    )
    THEN
        RAISE EXCEPTION
            'A cleaned program maps to multiple colleges or has no college; resolve it before loading shared.dim_program';
    END IF;
END
$$;

INSERT INTO shared.dim_college (college_code, college_name)
VALUES
    ('CCS', 'College of Computer Studies'),
    ('CoE', 'College of Engineering'),
    ('CBA', 'College of Business Administration'),
    ('CAL', 'College of Arts and Letters'),
    ('CoS', 'College of Science')
ON CONFLICT (college_code) DO UPDATE
SET college_name = EXCLUDED.college_name;

INSERT INTO shared.dim_program (program_code, college_key)
SELECT DISTINCT
    s.program_code,
    c.college_key
FROM int.int_enroll_students s
JOIN shared.dim_college c
    ON c.college_code = s.college_code
WHERE s.program_code IS NOT NULL
ON CONFLICT (program_code) DO UPDATE
SET college_key = EXCLUDED.college_key;

INSERT INTO shared.dim_student (
    student_id,
    full_name,
    program_key,
    year_level,
    valid_from,
    valid_to,
    is_current
)
SELECT
    s.student_id,
    s.full_name,
    p.program_key,
    s.year_level,
    DATE '1900-01-01',
    DATE '9999-12-31',
    true
FROM int.int_enroll_students s
LEFT JOIN shared.dim_program p
    ON p.program_code = s.program_code
ON CONFLICT (student_id, valid_from) DO UPDATE
SET full_name = EXCLUDED.full_name,
    program_key = EXCLUDED.program_key,
    year_level = EXCLUDED.year_level,
    valid_to = EXCLUDED.valid_to,
    is_current = EXCLUDED.is_current;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM shared.dim_term
        WHERE term_key = -1
          AND term_code = 'NO_TERM'
    )
    THEN
        RAISE EXCEPTION
            'shared.dim_term is missing the required no-term row';
    END IF;

    IF (
        SELECT count(*)
        FROM shared.dim_term
        WHERE term_code IN ('2025-1', '2025-2', '2025-3')
    ) <> 3
    THEN
        RAISE EXCEPTION
            'shared.dim_term must contain the 2025-1, 2025-2, and 2025-3 terms';
    END IF;
END
$$;

COMMIT;

-- Verification queries:
-- Checks the shared table counts and reviewed the college, program,
-- student, and term records. The buyer comparison also shows which student
-- customers appear in the enrollment extract, some older students may not.
/*
SELECT 'shared.dim_college' AS dimension_name, count(*) AS row_count
FROM shared.dim_college
UNION ALL
SELECT 'shared.dim_program', count(*)
FROM shared.dim_program
UNION ALL
SELECT 'shared.dim_student', count(*)
FROM shared.dim_student
UNION ALL
SELECT 'shared.dim_term', count(*)
FROM shared.dim_term
ORDER BY dimension_name;

SELECT college_code, college_name
FROM shared.dim_college
ORDER BY college_code;

SELECT p.program_code, c.college_code, c.college_name
FROM shared.dim_program p
JOIN shared.dim_college c
    ON c.college_key = p.college_key
ORDER BY p.program_code
LIMIT 10;

SELECT student_key, student_id, full_name, program_key, year_level,
       valid_from, valid_to, is_current
FROM shared.dim_student
ORDER BY student_id
LIMIT 10;

SELECT term_key, term_code, academic_year, term_name, start_date, end_date
FROM shared.dim_term
ORDER BY term_key;

SELECT
    count(DISTINCT c.customer_id) AS registered_student_buyers,
    count(DISTINCT c.customer_id)
        FILTER (WHERE s.student_key IS NOT NULL) AS buyers_found_in_shared_students,
    count(DISTINCT c.customer_id)
        FILTER (WHERE s.student_key IS NULL) AS student_buyers_not_in_shared_students
FROM mart.dim_customer c
LEFT JOIN shared.dim_student s
    ON s.student_id = c.student_id
   AND s.is_current
   AND s.valid_to = DATE '9999-12-31'
WHERE c.customer_type = 'STUDENT';
*/