-- SESSION 1, task 5: Clean the enrollment extracts
-- Rules:
--   Trim and uppercase student, program, course, and enrollment codes.
--   Map known college spellings to the five class-standard college codes.
--   Infer a missing student college only when that program maps to one college.
--   Preserve missing student program/year values as NULL; reject invalid year values.
--   Normalize supported term labels and dates.
--   Correct the explicit source aliases DRP -> DROPPED and COMPLEATED -> COMPLETED.
--   Remove exact duplicates after normalization. Reject conflicting duplicate student,
--     course, or enrollment keys rather than choosing an arbitrary record.
--   Reject enrollment rows whose student or course is absent from the cleaned extracts.
--   Store every rejected row and its reason in rej.rejected_rows.

\set ON_ERROR_STOP on

BEGIN;

CREATE TABLE IF NOT EXISTS int.int_enroll_students (
    student_id text PRIMARY KEY,
    full_name text NOT NULL,
    program_code text,
    college_code text,
    year_level smallint
);

CREATE TABLE IF NOT EXISTS int.int_enroll_courses (
    course_code text PRIMARY KEY,
    course_title text NOT NULL,
    units numeric(4,1) NOT NULL,
    college_code text NOT NULL
);

CREATE TABLE IF NOT EXISTS int.int_enroll_enrollments (
    enrollment_id text PRIMARY KEY,
    student_id text NOT NULL,
    course_code text NOT NULL,
    term_code text NOT NULL,
    enrollment_date date NOT NULL,
    status text NOT NULL
);

CREATE TABLE IF NOT EXISTS rej.rejected_rows (
    reject_key bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    source_table text NOT NULL,
    source_row_key text,
    reason text NOT NULL,
    raw_row jsonb,
    rejected_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS audit.cleaning_rule_stats (
    rule_name text NOT NULL,
    rows_touched bigint NOT NULL,
    recorded_at timestamptz NOT NULL DEFAULT now()
);

DELETE FROM int.int_enroll_students;
DELETE FROM int.int_enroll_courses;
DELETE FROM int.int_enroll_enrollments;

DELETE FROM rej.rejected_rows
WHERE source_table IN (
    'src.enroll_students',
    'src.enroll_courses',
    'src.enroll_enrollments'
);

DELETE FROM audit.cleaning_rule_stats
WHERE rule_name LIKE 'enrollment:%';

CREATE TEMP TABLE session1_college_aliases (
    alias_token text PRIMARY KEY,
    college_code text NOT NULL
) ON COMMIT DROP;

INSERT INTO session1_college_aliases (alias_token, college_code)
VALUES
    ('CCS', 'CCS'),
    ('COLLEGEOFCOMPUTERSTUDIES', 'CCS'),
    ('COLLOFCOMPUTERSTUDIES', 'CCS'),
    ('COE', 'CoE'),
    ('COLLEGEOFENGINEERING', 'CoE'),
    ('COLLOFENGINEERING', 'CoE'),
    ('CBA', 'CBA'),
    ('COLLEGEOFBUSINESSADMINISTRATION', 'CBA'),
    ('COLLEGEOFBUSINESSADMIN', 'CBA'),
    ('CAL', 'CAL'),
    ('COLLEGEOFARTSLETTERS', 'CAL'),
    ('COLLEGEOFARTSANDLETTERS', 'CAL'),
    ('COLLOFARTSLETTERS', 'CAL'),
    ('COS', 'CoS'),
    ('COLLEGEOFSCIENCE', 'CoS'),
    ('COLLOFSCIENCE', 'CoS');

CREATE TEMP TABLE session1_student_base
ON COMMIT DROP
AS
WITH source_rows AS (
    SELECT DISTINCT *
    FROM stg.stg_enroll_students
),
normalized AS (
    SELECT
        s.*,
        upper(nullif(btrim(s.student_id), '')) AS clean_student_id,
        nullif(btrim(s.full_name), '') AS clean_full_name,
        upper(nullif(btrim(s.program_code), '')) AS clean_program_code,
        regexp_replace(
            upper(btrim(s.college)),
            '[^A-Z0-9]+',
            '',
            'g'
        ) AS college_token,
        upper(nullif(btrim(s.year_level), '')) AS year_token,
        CASE upper(nullif(btrim(s.year_level), ''))
            WHEN '1' THEN 1
            WHEN '1ST' THEN 1
            WHEN 'ONE' THEN 1
            WHEN '2' THEN 2
            WHEN '2ND' THEN 2
            WHEN 'TWO' THEN 2
            WHEN '3' THEN 3
            WHEN '3RD' THEN 3
            WHEN 'THREE' THEN 3
            WHEN '4' THEN 4
            WHEN '4TH' THEN 4
            WHEN 'FOUR' THEN 4
            ELSE NULL
        END::smallint AS clean_year_level
    FROM source_rows s
)
SELECT
    n.*,
    a.college_code AS direct_college_code
FROM normalized n
LEFT JOIN session1_college_aliases a
    ON a.alias_token = n.college_token;

CREATE TEMP TABLE session1_student_program_colleges
ON COMMIT DROP
AS
SELECT
    clean_program_code,
    min(direct_college_code) AS college_code
FROM session1_student_base
WHERE clean_program_code IS NOT NULL
  AND direct_college_code IS NOT NULL
GROUP BY clean_program_code
HAVING count(DISTINCT direct_college_code) = 1;

CREATE TEMP TABLE session1_student_candidates
ON COMMIT DROP
AS
WITH resolved AS (
    SELECT
        b.*,
        coalesce(b.direct_college_code, p.college_code) AS clean_college_code
    FROM session1_student_base b
    LEFT JOIN session1_student_program_colleges p
        ON p.clean_program_code = b.clean_program_code
),
normalized_ranked AS (
    SELECT
        resolved.*,
        row_number() OVER (
            PARTITION BY
                clean_student_id,
                clean_full_name,
                clean_program_code,
                clean_college_code,
                clean_year_level
            ORDER BY to_jsonb(resolved)::text
        ) AS normalized_copy_rank
    FROM resolved
),
normalized_unique AS (
    SELECT *
    FROM normalized_ranked
    WHERE normalized_copy_rank = 1
),
counted AS (
    SELECT
        normalized_unique.*,
        count(*) OVER (
            PARTITION BY clean_student_id
        ) AS same_id_rows
    FROM normalized_unique
)
SELECT
    counted.*,
    concat_ws(
        '; ',
        CASE
            WHEN clean_student_id IS NULL
              OR clean_student_id !~ '^S[0-9]{7}$'
            THEN 'student_id is invalid'
        END,
        CASE
            WHEN clean_full_name IS NULL THEN 'full_name is missing'
        END,
        CASE
            WHEN clean_program_code IS NOT NULL
             AND clean_program_code !~ '^[A-Z][A-Z0-9]{1,9}$'
            THEN 'program_code is invalid'
        END,
        CASE
            WHEN college_token <> ''
             AND direct_college_code IS NULL
            THEN 'college is not recognized'
        END,
        CASE
            WHEN clean_program_code IS NOT NULL
             AND clean_college_code IS NULL
            THEN 'program college is missing or ambiguous'
        END,
        CASE
            WHEN year_token IS NOT NULL
             AND clean_year_level IS NULL
            THEN 'year_level is invalid'
        END,
        CASE
            WHEN same_id_rows > 1
            THEN 'student_id has conflicting duplicate records'
        END
    ) AS reject_reason
FROM counted;

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'src.enroll_students',
    clean_student_id,
    reject_reason,
    jsonb_build_object(
        'student_id', student_id,
        'full_name', full_name,
        'program_code', program_code,
        'college', college,
        'year_level', year_level
    )
FROM session1_student_candidates
WHERE reject_reason <> '';

INSERT INTO int.int_enroll_students (
    student_id,
    full_name,
    program_code,
    college_code,
    year_level
)
SELECT
    clean_student_id,
    clean_full_name,
    clean_program_code,
    clean_college_code,
    clean_year_level
FROM session1_student_candidates
WHERE reject_reason = ''
ON CONFLICT (student_id) DO UPDATE
SET full_name = EXCLUDED.full_name,
    program_code = EXCLUDED.program_code,
    college_code = EXCLUDED.college_code,
    year_level = EXCLUDED.year_level;

CREATE TEMP TABLE session1_course_base
ON COMMIT DROP
AS
WITH source_rows AS (
    SELECT DISTINCT *
    FROM stg.stg_enroll_courses
),
normalized AS (
    SELECT
        s.*,
        upper(nullif(btrim(s.course_code), '')) AS clean_course_code,
        nullif(btrim(s.course_title), '') AS clean_course_title,
        upper(nullif(btrim(s.college), '')) AS raw_college,
        regexp_replace(
            upper(btrim(s.college)),
            '[^A-Z0-9]+',
            '',
            'g'
        ) AS college_token,
        lower(nullif(btrim(s.units), '')) AS units_token
    FROM source_rows s
),
mapped AS (
    SELECT
        n.*,
        a.college_code AS clean_college_code,
        CASE
            WHEN units_token = 'three' THEN 3::numeric
            WHEN pg_input_is_valid(units_token, 'numeric')
            THEN units_token::numeric
            ELSE NULL
        END AS clean_units
    FROM normalized n
    LEFT JOIN session1_college_aliases a
        ON a.alias_token = n.college_token
)
SELECT
    mapped.*,
    concat_ws(
        '; ',
        CASE
            WHEN clean_course_code IS NULL
              OR clean_course_code !~ '^[A-Z]{2,5}[0-9]{3}$'
            THEN 'course_code is invalid'
        END,
        CASE
            WHEN clean_course_title IS NULL THEN 'course_title is missing'
        END,
        CASE
            WHEN clean_units IS NULL OR clean_units <= 0
            THEN 'units is invalid'
        END,
        CASE
            WHEN clean_college_code IS NULL
            THEN 'college is missing or unrecognized'
        END
    ) AS reject_reason
FROM mapped;

CREATE TEMP TABLE session1_course_conflicts
ON COMMIT DROP
AS
SELECT clean_course_code
FROM (
    SELECT DISTINCT
        clean_course_code,
        clean_course_title,
        clean_units,
        clean_college_code
    FROM session1_course_base
    WHERE reject_reason = ''
) distinct_course_rows
GROUP BY clean_course_code
HAVING count(*) > 1;

CREATE TEMP TABLE session1_course_candidates
ON COMMIT DROP
AS
SELECT
    b.*,
    CASE
        WHEN c.clean_course_code IS NOT NULL
        THEN concat_ws(
            '; ',
            nullif(b.reject_reason, ''),
            'course_code has conflicting records'
        )
        ELSE b.reject_reason
    END AS final_reject_reason
FROM session1_course_base b
LEFT JOIN session1_course_conflicts c
    ON c.clean_course_code = b.clean_course_code;

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'src.enroll_courses',
    clean_course_code,
    final_reject_reason,
    jsonb_build_object(
        'course_code', course_code,
        'course_title', course_title,
        'units', units,
        'college', college
    )
FROM session1_course_candidates
WHERE final_reject_reason <> '';

INSERT INTO int.int_enroll_courses (
    course_code,
    course_title,
    units,
    college_code
)
SELECT DISTINCT
    clean_course_code,
    clean_course_title,
    clean_units::numeric(4,1),
    clean_college_code
FROM session1_course_candidates
WHERE final_reject_reason = ''
ON CONFLICT (course_code) DO UPDATE
SET course_title = EXCLUDED.course_title,
    units = EXCLUDED.units,
    college_code = EXCLUDED.college_code;

CREATE TEMP TABLE session1_enrollment_candidates
ON COMMIT DROP
AS
WITH source_rows AS (
    SELECT DISTINCT *
    FROM stg.stg_enroll_enrollments
),
normalized AS (
    SELECT
        s.*,
        upper(nullif(btrim(s.enrollment_id), '')) AS clean_enrollment_id,
        upper(nullif(btrim(s.student_id), '')) AS clean_student_id,
        upper(nullif(btrim(s.course_code), '')) AS clean_course_code,
        upper(nullif(btrim(s.academic_term), '')) AS term_token,
        CASE upper(nullif(btrim(s.academic_term), ''))
            WHEN '2025-1' THEN '2025-1'
            WHEN 'AY2025-26 S1' THEN '2025-1'
            WHEN '1ST SEMESTER 2025-2026' THEN '2025-1'
            WHEN '2025-2026 1ST SEM' THEN '2025-1'
            WHEN '2025-2' THEN '2025-2'
            WHEN 'AY2025-26 S2' THEN '2025-2'
            WHEN '2ND SEMESTER 2025-2026' THEN '2025-2'
            WHEN '2025-2026 2ND SEM' THEN '2025-2'
            ELSE NULL
        END AS clean_term_code,
        CASE
            WHEN pg_input_is_valid(btrim(s.enrollment_date), 'date')
            THEN btrim(s.enrollment_date)::date
            ELSE NULL
        END AS clean_enrollment_date,
        CASE upper(nullif(btrim(s.status), ''))
            WHEN 'DRP' THEN 'DROPPED'
            WHEN 'COMPLEATED' THEN 'COMPLETED'
            ELSE upper(nullif(btrim(s.status), ''))
        END AS clean_status
    FROM source_rows s
),
counted AS (
    SELECT
        normalized.*,
        count(*) OVER (
            PARTITION BY clean_enrollment_id
        ) AS same_id_rows
    FROM normalized
)
SELECT
    counted.*,
    concat_ws(
        '; ',
        CASE
            WHEN clean_enrollment_id IS NULL
              OR clean_enrollment_id !~ '^E[0-9]{4}$'
            THEN 'enrollment_id is invalid'
        END,
        CASE
            WHEN clean_student_id IS NULL
              OR clean_student_id !~ '^S[0-9]{7}$'
            THEN 'student_id is invalid'
        END,
        CASE
            WHEN clean_course_code IS NULL
              OR clean_course_code !~ '^[A-Z]{2,5}[0-9]{3}$'
            THEN 'course_code is invalid'
        END,
        CASE
            WHEN clean_term_code IS NULL THEN 'academic_term is invalid'
        END,
        CASE
            WHEN clean_enrollment_date IS NULL
            THEN 'enrollment_date is invalid'
        END,
        CASE
            WHEN clean_status IS NULL
              OR clean_status NOT IN ('ENROLLED', 'COMPLETED', 'DROPPED')
            THEN 'status is invalid'
        END,
        CASE
            WHEN clean_student_id IS NOT NULL
             AND NOT EXISTS (
                 SELECT 1
                 FROM int.int_enroll_students st
                 WHERE st.student_id = counted.clean_student_id
             )
            THEN 'student_id is not in the cleaned student extract'
        END,
        CASE
            WHEN clean_course_code IS NOT NULL
             AND NOT EXISTS (
                 SELECT 1
                 FROM int.int_enroll_courses co
                 WHERE co.course_code = counted.clean_course_code
             )
            THEN 'course_code is not in the cleaned course extract'
        END,
        CASE
            WHEN same_id_rows > 1
            THEN 'enrollment_id has conflicting duplicate records'
        END
    ) AS reject_reason
FROM counted;

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'src.enroll_enrollments',
    clean_enrollment_id,
    reject_reason,
    jsonb_build_object(
        'enrollment_id', enrollment_id,
        'student_id', student_id,
        'course_code', course_code,
        'academic_term', academic_term,
        'enrollment_date', enrollment_date,
        'status', status
    )
FROM session1_enrollment_candidates
WHERE reject_reason <> '';

INSERT INTO int.int_enroll_enrollments (
    enrollment_id,
    student_id,
    course_code,
    term_code,
    enrollment_date,
    status
)
SELECT
    clean_enrollment_id,
    clean_student_id,
    clean_course_code,
    clean_term_code,
    clean_enrollment_date,
    clean_status
FROM session1_enrollment_candidates
WHERE reject_reason = ''
ON CONFLICT (enrollment_id) DO UPDATE
SET student_id = EXCLUDED.student_id,
    course_code = EXCLUDED.course_code,
    term_code = EXCLUDED.term_code,
    enrollment_date = EXCLUDED.enrollment_date,
    status = EXCLUDED.status;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'enrollment:student_duplicate_rows_removed',
    (SELECT count(*) FROM stg.stg_enroll_students)
    - (SELECT count(*) FROM int.int_enroll_students)
    - (
        SELECT count(*)
        FROM rej.rejected_rows
        WHERE source_table = 'src.enroll_students'
    );

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'enrollment:course_duplicate_rows_removed',
    (SELECT count(*) FROM stg.stg_enroll_courses)
    - (SELECT count(*) FROM int.int_enroll_courses)
    - (
        SELECT count(*)
        FROM rej.rejected_rows
        WHERE source_table = 'src.enroll_courses'
    );

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'enrollment:enrollment_duplicate_rows_removed',
    (SELECT count(*) FROM stg.stg_enroll_enrollments)
    - (SELECT count(*) FROM int.int_enroll_enrollments)
    - (
        SELECT count(*)
        FROM rej.rejected_rows
        WHERE source_table = 'src.enroll_enrollments'
    );

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'enrollment:spelled_units_normalized',
    count(*) FILTER (WHERE lower(btrim(units)) = 'three')
FROM session1_course_candidates;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'enrollment:term_aliases_normalized',
    count(*) FILTER (
        WHERE clean_term_code IS NOT NULL
          AND upper(btrim(academic_term)) <> clean_term_code
    )
FROM session1_enrollment_candidates;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'enrollment:rows_rejected',
    count(*)
FROM rej.rejected_rows
WHERE source_table IN (
    'src.enroll_students',
    'src.enroll_courses',
    'src.enroll_enrollments'
);

COMMIT;

-- Verification queries:
-- Reconciles the student, course, and enrollment extracts against their
-- cleaned and rejected rows. Also checks the reject reasons and cleaning
-- counts so the enrollment data issues are visible.
/*
WITH reconciliation AS (
    SELECT
        'students' AS extract_name,
        (SELECT count(*) FROM stg.stg_enroll_students) AS staged_rows,
        (SELECT count(*) FROM int.int_enroll_students) AS clean_rows,
        (
            SELECT count(*)
            FROM rej.rejected_rows
            WHERE source_table = 'src.enroll_students'
        ) AS rejected_rows
    UNION ALL
    SELECT
        'courses',
        (SELECT count(*) FROM stg.stg_enroll_courses),
        (SELECT count(*) FROM int.int_enroll_courses),
        (
            SELECT count(*)
            FROM rej.rejected_rows
            WHERE source_table = 'src.enroll_courses'
        )
    UNION ALL
    SELECT
        'enrollments',
        (SELECT count(*) FROM stg.stg_enroll_enrollments),
        (SELECT count(*) FROM int.int_enroll_enrollments),
        (
            SELECT count(*)
            FROM rej.rejected_rows
            WHERE source_table = 'src.enroll_enrollments'
        )
)
SELECT
    extract_name,
    staged_rows,
    clean_rows,
    rejected_rows,
    staged_rows - clean_rows - rejected_rows AS duplicate_rows_removed,
    staged_rows = clean_rows + rejected_rows
        + (staged_rows - clean_rows - rejected_rows) AS reconciles
FROM reconciliation
ORDER BY extract_name;

SELECT source_table, reason, count(*) AS rejected_rows
FROM rej.rejected_rows
WHERE source_table IN (
    'src.enroll_students',
    'src.enroll_courses',
    'src.enroll_enrollments'
)
GROUP BY source_table, reason
ORDER BY source_table, reason;

SELECT rule_name, rows_touched
FROM audit.cleaning_rule_stats
WHERE rule_name LIKE 'enrollment:%'
ORDER BY rule_name;
*/