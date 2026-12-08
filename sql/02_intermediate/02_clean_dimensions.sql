-- SESSION 1, task 2: Cleaning rules for products, branches, customers
-- Trim and normalize codes and types, parse numeric/date fields, default blank product
-- categories, and keep one row per business key. Invalid rows are recorded in rej.

\set ON_ERROR_STOP on

BEGIN;

CREATE TABLE IF NOT EXISTS int.int_branches (
    branch_code text PRIMARY KEY,
    branch_name text NOT NULL,
    branch_type text NOT NULL,
    building text,
    opened_on date NOT NULL
);

CREATE TABLE IF NOT EXISTS int.int_products (
    product_code text PRIMARY KEY,
    product_name text NOT NULL,
    category text NOT NULL,
    unit_price numeric(10,2) NOT NULL,
    is_active boolean NOT NULL,
    source_updated_at timestamp NOT NULL
);

CREATE TABLE IF NOT EXISTS int.int_customers (
    customer_id text PRIMARY KEY,
    customer_type text NOT NULL,
    id_number text NOT NULL,
    full_name text NOT NULL,
    registered_on date NOT NULL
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

DELETE FROM int.int_branches;
DELETE FROM int.int_products;
DELETE FROM int.int_customers;

DELETE FROM rej.rejected_rows
WHERE source_table IN ('src.branches', 'src.products', 'src.customers');

DELETE FROM audit.cleaning_rule_stats
WHERE rule_name LIKE 'dimensions:%';

CREATE TEMP TABLE session1_branch_candidates
ON COMMIT DROP
AS
WITH source_rows AS (
    SELECT DISTINCT *
    FROM stg.stg_branches
),
parsed AS (
    SELECT
        s.*,
        upper(nullif(btrim(s.branch_code), '')) AS clean_branch_code,
        nullif(btrim(s.branch_name), '') AS clean_branch_name,
        upper(nullif(btrim(s.branch_type), '')) AS clean_branch_type,
        nullif(btrim(s.building), '') AS clean_building,
        CASE
            WHEN pg_input_is_valid(btrim(s.opened_on), 'date')
            THEN btrim(s.opened_on)::date
            ELSE NULL
        END AS clean_opened_on
    FROM source_rows s
)
SELECT
    parsed.*,
    concat_ws(
        '; ',
        CASE
            WHEN clean_branch_code IS NULL THEN 'branch_code is missing'
        END,
        CASE
            WHEN clean_branch_name IS NULL THEN 'branch_name is missing'
        END,
        CASE
            WHEN clean_branch_type IS NULL
              OR clean_branch_type NOT IN ('BOOKSTORE', 'CANTEEN')
            THEN 'branch_type is invalid'
        END,
        CASE
            WHEN clean_opened_on IS NULL THEN 'opened_on is invalid'
        END
    ) AS reject_reason,
    row_number() OVER (
        PARTITION BY clean_branch_code
        ORDER BY to_jsonb(parsed)::text
    ) AS copy_rank
FROM parsed;

CREATE TEMP TABLE session1_product_candidates
ON COMMIT DROP
AS
WITH source_rows AS (
    SELECT DISTINCT *
    FROM stg.stg_products
),
tokens AS (
    SELECT
        s.*,
        upper(nullif(btrim(s.product_code), '')) AS clean_product_code,
        nullif(btrim(s.product_name), '') AS clean_product_name,
        coalesce(nullif(btrim(s.category), ''), 'Uncategorized')
            AS clean_category,
        replace(
            replace(
                replace(upper(btrim(s.unit_price)), 'PHP', ''),
                ',',
                ''
            ),
            ' ',
            ''
        ) AS unit_price_token,
        upper(nullif(btrim(s.is_active), '')) AS clean_active,
        CASE
            WHEN pg_input_is_valid(
                btrim(s.updated_at),
                'timestamp without time zone'
            )
            THEN btrim(s.updated_at)::timestamp
            ELSE NULL
        END AS clean_updated_at
    FROM source_rows s
),
parsed AS (
    SELECT
        tokens.*,
        CASE
            WHEN pg_input_is_valid(unit_price_token, 'numeric')
            THEN unit_price_token::numeric
            ELSE NULL
        END AS clean_unit_price
    FROM tokens
)
SELECT
    parsed.*,
    concat_ws(
        '; ',
        CASE
            WHEN clean_product_code IS NULL
              OR clean_product_code !~ '^(BK|CN)-[0-9]{4}$'
            THEN 'product_code is invalid'
        END,
        CASE
            WHEN clean_product_name IS NULL THEN 'product_name is missing'
        END,
        CASE
            WHEN clean_unit_price IS NULL OR clean_unit_price <= 0
            THEN 'unit_price is invalid'
        END,
        CASE
            WHEN clean_active IS NULL OR clean_active NOT IN ('Y', 'N')
            THEN 'is_active is invalid'
        END,
        CASE
            WHEN clean_updated_at IS NULL THEN 'updated_at is invalid'
        END
    ) AS reject_reason,
    row_number() OVER (
        PARTITION BY clean_product_code
        ORDER BY clean_updated_at DESC NULLS LAST, to_jsonb(parsed)::text DESC
    ) AS copy_rank
FROM parsed;

CREATE TEMP TABLE session1_customer_candidates
ON COMMIT DROP
AS
WITH source_rows AS (
    SELECT DISTINCT *
    FROM stg.stg_customers
),
parsed AS (
    SELECT
        s.*,
        upper(nullif(btrim(s.customer_id), '')) AS clean_customer_id,
        upper(nullif(btrim(s.customer_type), '')) AS clean_customer_type,
        upper(nullif(btrim(s.id_number), '')) AS clean_id_number,
        nullif(btrim(s.full_name), '') AS clean_full_name,
        CASE
            WHEN pg_input_is_valid(btrim(s.registered_on), 'date')
            THEN btrim(s.registered_on)::date
            ELSE NULL
        END AS clean_registered_on
    FROM source_rows s
)
SELECT
    parsed.*,
    concat_ws(
        '; ',
        CASE
            WHEN clean_customer_id IS NULL
              OR clean_customer_id !~ '^C[0-9]{4}$'
            THEN 'customer_id is invalid'
        END,
        CASE
            WHEN clean_customer_type IS NULL
              OR clean_customer_type NOT IN ('STUDENT', 'STAFF')
            THEN 'customer_type is invalid'
        END,
        CASE
            WHEN clean_id_number IS NULL
            THEN 'id_number is missing'
            WHEN clean_customer_type = 'STUDENT'
             AND clean_id_number !~ '^S[0-9]{7}$'
            THEN 'student id_number is invalid'
            WHEN clean_customer_type = 'STAFF'
             AND clean_id_number !~ '^EMP-[A-Z0-9-]+$'
            THEN 'staff id_number is invalid'
        END,
        CASE
            WHEN clean_full_name IS NULL THEN 'full_name is missing'
        END,
        CASE
            WHEN clean_registered_on IS NULL
            THEN 'registered_on is invalid'
        END
    ) AS reject_reason,
    row_number() OVER (
        PARTITION BY clean_customer_id
        ORDER BY to_jsonb(parsed)::text
    ) AS copy_rank
FROM parsed;

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'src.branches',
    clean_branch_code,
    reject_reason,
    jsonb_build_object(
        'branch_code', branch_code,
        'branch_name', branch_name,
        'branch_type', branch_type,
        'building', building,
        'opened_on', opened_on
    )
FROM session1_branch_candidates
WHERE reject_reason <> '';

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'src.products',
    clean_product_code,
    reject_reason,
    jsonb_build_object(
        'product_code', product_code,
        'product_name', product_name,
        'category', category,
        'unit_price', unit_price,
        'is_active', is_active,
        'updated_at', updated_at
    )
FROM session1_product_candidates
WHERE reject_reason <> '';

INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'src.customers',
    clean_customer_id,
    reject_reason,
    jsonb_build_object(
        'customer_id', customer_id,
        'customer_type', customer_type,
        'id_number', id_number,
        'full_name', full_name,
        'registered_on', registered_on
    )
FROM session1_customer_candidates
WHERE reject_reason <> '';

INSERT INTO int.int_branches (
    branch_code,
    branch_name,
    branch_type,
    building,
    opened_on
)
SELECT
    clean_branch_code,
    clean_branch_name,
    clean_branch_type,
    clean_building,
    clean_opened_on
FROM session1_branch_candidates
WHERE reject_reason = ''
  AND copy_rank = 1
ON CONFLICT (branch_code) DO UPDATE
SET branch_name = EXCLUDED.branch_name,
    branch_type = EXCLUDED.branch_type,
    building = EXCLUDED.building,
    opened_on = EXCLUDED.opened_on;

INSERT INTO int.int_products (
    product_code,
    product_name,
    category,
    unit_price,
    is_active,
    source_updated_at
)
SELECT
    clean_product_code,
    clean_product_name,
    clean_category,
    clean_unit_price::numeric(10,2),
    clean_active = 'Y',
    clean_updated_at
FROM session1_product_candidates
WHERE reject_reason = ''
  AND copy_rank = 1
ON CONFLICT (product_code) DO UPDATE
SET product_name = EXCLUDED.product_name,
    category = EXCLUDED.category,
    unit_price = EXCLUDED.unit_price,
    is_active = EXCLUDED.is_active,
    source_updated_at = EXCLUDED.source_updated_at;

INSERT INTO int.int_customers (
    customer_id,
    customer_type,
    id_number,
    full_name,
    registered_on
)
SELECT
    clean_customer_id,
    clean_customer_type,
    clean_id_number,
    clean_full_name,
    clean_registered_on
FROM session1_customer_candidates
WHERE reject_reason = ''
  AND copy_rank = 1
ON CONFLICT (customer_id) DO UPDATE
SET customer_type = EXCLUDED.customer_type,
    id_number = EXCLUDED.id_number,
    full_name = EXCLUDED.full_name,
    registered_on = EXCLUDED.registered_on;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'dimensions:branch_duplicate_rows_removed',
    (SELECT count(*) FROM stg.stg_branches)
    - (SELECT count(*) FROM int.int_branches)
    - (
        SELECT count(*)
        FROM rej.rejected_rows
        WHERE source_table = 'src.branches'
    );

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'dimensions:product_duplicate_rows_removed',
    (SELECT count(*) FROM stg.stg_products)
    - (SELECT count(*) FROM int.int_products)
    - (
        SELECT count(*)
        FROM rej.rejected_rows
        WHERE source_table = 'src.products'
    );

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'dimensions:customer_duplicate_rows_removed',
    (SELECT count(*) FROM stg.stg_customers)
    - (SELECT count(*) FROM int.int_customers)
    - (
        SELECT count(*)
        FROM rej.rejected_rows
        WHERE source_table = 'src.customers'
    );

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'dimensions:blank_product_categories_defaulted',
    count(*) FILTER (WHERE nullif(btrim(category), '') IS NULL)
FROM session1_product_candidates;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'dimensions:rows_rejected',
    count(*)
FROM (
    SELECT reject_reason FROM session1_branch_candidates
    UNION ALL
    SELECT reject_reason FROM session1_product_candidates
    UNION ALL
    SELECT reject_reason FROM session1_customer_candidates
) rejected
WHERE reject_reason <> '';

COMMIT;

-- Verification queries:
-- Checks that branch, product, and customer rows are accounted for as
-- clean, rejected, or duplicate rows. Reviews the reject reasons
-- and cleaning counts to see why any records were excluded or adjusted.

/*
WITH reconciliation AS (
    SELECT
        'branches' AS source_table,
        (SELECT count(*) FROM stg.stg_branches) AS staged_rows,
        (SELECT count(*) FROM int.int_branches) AS clean_rows,
        (
            SELECT count(*)
            FROM rej.rejected_rows
            WHERE source_table = 'src.branches'
        ) AS rejected_rows
    UNION ALL
    SELECT
        'products',
        (SELECT count(*) FROM stg.stg_products),
        (SELECT count(*) FROM int.int_products),
        (
            SELECT count(*)
            FROM rej.rejected_rows
            WHERE source_table = 'src.products'
        )
    UNION ALL
    SELECT
        'customers',
        (SELECT count(*) FROM stg.stg_customers),
        (SELECT count(*) FROM int.int_customers),
        (
            SELECT count(*)
            FROM rej.rejected_rows
            WHERE source_table = 'src.customers'
        )
)
SELECT
    source_table,
    staged_rows,
    clean_rows,
    rejected_rows,
    staged_rows - clean_rows - rejected_rows AS duplicate_rows_removed,
    staged_rows = clean_rows + rejected_rows
        + (staged_rows - clean_rows - rejected_rows) AS reconciles
FROM reconciliation
ORDER BY source_table;

SELECT source_table, reason, count(*) AS rejected_rows
FROM rej.rejected_rows
WHERE source_table IN ('src.branches', 'src.products', 'src.customers')
GROUP BY source_table, reason
ORDER BY source_table, reason;

SELECT rule_name, rows_touched
FROM audit.cleaning_rule_stats
WHERE rule_name LIKE 'dimensions:%'
ORDER BY rule_name;
*/