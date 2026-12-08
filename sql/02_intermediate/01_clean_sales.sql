-- SESSION 1, task 2: Clean sales
-- Rules:
--   Trim and uppercase receipt, branch, product, customer, transaction, and payment codes.
--   Parse valid timestamps; reject impossible or unrecognized dates.
--   Treat a blank discount as zero.
--   Remove exact duplicates; for conflicting receipt lines keep the newest updated_at.
--   Reject invalid required values and retain each rejected raw row and reason.
-- Evidence: your list of cleaning rules, and a count of rows fixed by each rule.

\set ON_ERROR_STOP on

-- CDC callers supply a staged batch relation and own the transaction. In that
-- mode return only the temporary candidates; do not replace Session 1 outputs.
\if :{?sales_batch_input}
    \set sales_input :sales_batch_input
\else
    \set sales_input stg.stg_sales
BEGIN;

CREATE TABLE IF NOT EXISTS int.int_sales (
    receipt_no text NOT NULL,
    line_no integer NOT NULL,
    sold_at timestamp NOT NULL,
    branch_code text NOT NULL,
    product_code text NOT NULL,
    customer_id text,
    txn_type text NOT NULL,
    quantity integer NOT NULL,
    unit_price numeric(10,2) NOT NULL,
    discount_amount numeric(10,2) NOT NULL,
    line_amount numeric(12,2) NOT NULL,
    payment_method text,
    source_updated_at timestamp NOT NULL,
    PRIMARY KEY (receipt_no, line_no)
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

DELETE FROM int.int_sales;
DELETE FROM rej.rejected_rows
WHERE source_table = 'src.sales';
DELETE FROM audit.cleaning_rule_stats
WHERE rule_name LIKE 'sales:%';
\endif

\if :{?sales_event_partition}
    \set event_partition :sales_event_partition
\else
    \set event_partition 'NULL::bigint'
\endif
\if :{?sales_products_input}
    \set products_input :sales_products_input
\else
    \set products_input stg.stg_products
\endif
CREATE TEMP TABLE session1_sales_candidates
ON COMMIT DROP
AS
WITH exact_deduplicated AS (
    SELECT DISTINCT *
    FROM :sales_input
),
normalized_keys AS (
    SELECT
        d.*,
        upper(btrim(d.receipt_no)) AS key_receipt,
        CASE
            WHEN pg_input_is_valid(btrim(d.line_no), 'integer')
            THEN btrim(d.line_no)::integer
            ELSE NULL
        END AS key_line
    FROM exact_deduplicated d
),
ranked AS (
    SELECT
        d.*,
        row_number() OVER (
            PARTITION BY :event_partition,
                CASE
                    WHEN d.key_receipt IS NOT NULL
                     AND d.key_receipt <> ''
                     AND d.key_line >= 1
                    THEN d.key_receipt
                END,
                CASE
                    WHEN d.key_receipt IS NOT NULL
                     AND d.key_receipt <> ''
                     AND d.key_line >= 1
                    THEN d.key_line
                END,
                CASE
                    WHEN d.key_receipt IS NULL
                      OR d.key_receipt = ''
                      OR d.key_line IS NULL
                      OR d.key_line < 1
                    THEN (
                        to_jsonb(d)
                        - 'key_receipt'
                        - 'key_line'
                    )::text
                END
            ORDER BY
                CASE
                    WHEN pg_input_is_valid(
                        btrim(d.updated_at),
                        'timestamp without time zone'
                    )
                    THEN btrim(d.updated_at)::timestamp
                    ELSE NULL
                END DESC NULLS LAST,
                (
                    to_jsonb(d)
                    - 'key_receipt'
                    - 'key_line'
                )::text DESC
        ) AS copy_rank
    FROM normalized_keys d
),
latest AS (
    SELECT *
    FROM ranked
    WHERE copy_rank = 1
),
tokens AS (
    SELECT
        l.*,
        l.key_receipt AS clean_receipt,
        l.key_line AS clean_line,
        upper(btrim(l.branch_code)) AS clean_branch,
        upper(btrim(l.product_code)) AS clean_product,
        CASE
            WHEN nullif(btrim(l.customer_id), '') IS NULL THEN NULL
            ELSE upper(btrim(l.customer_id))
        END AS clean_customer,
        upper(btrim(l.txn_type)) AS clean_txn,
        CASE
            WHEN pg_input_is_valid(btrim(l.quantity), 'integer')
            THEN btrim(l.quantity)::integer
            ELSE NULL
        END AS clean_quantity,
        replace(
            replace(
                replace(upper(btrim(l.unit_price)), 'PHP', ''),
                ',',
                ''
            ),
            ' ',
            ''
        ) AS unit_price_token,
        replace(
            replace(
                replace(upper(btrim(l.discount)), 'PHP', ''),
                ',',
                ''
            ),
            ' ',
            ''
        ) AS discount_token,
        replace(
            replace(
                replace(upper(btrim(l.line_total)), 'PHP', ''),
                ',',
                ''
            ),
            ' ',
            ''
        ) AS line_total_token,
        -- Convert the POS month/day/year export to ISO before parsing. This
        -- keeps the result independent of the database session's DateStyle.
        CASE
            WHEN btrim(l.sold_at) ~
                 '^[0-9]{2}/[0-9]{2}/[0-9]{4} [0-9]{2}:[0-9]{2}:[0-9]{2}$'
            THEN substring(btrim(l.sold_at), 7, 4) || '-'
              || substring(btrim(l.sold_at), 1, 2) || '-'
              || substring(btrim(l.sold_at), 4, 2)
              || substring(btrim(l.sold_at), 11)
        END AS slash_sold_at_iso,
        upper(nullif(btrim(l.payment_method), '')) AS clean_payment
    FROM latest l
),
typed AS (
    SELECT
        t.*,
        CASE
            WHEN btrim(t.sold_at) ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2} '
             AND pg_input_is_valid(
                    btrim(t.sold_at),
                    'timestamp without time zone'
                 )
            THEN btrim(t.sold_at)::timestamp
            WHEN btrim(t.sold_at) ~
                 '^[0-9]{1,2}-[A-Za-z]{3}-[0-9]{4} '
             AND pg_input_is_valid(
                    btrim(t.sold_at),
                    'timestamp without time zone'
                 )
            THEN btrim(t.sold_at)::timestamp
            WHEN pg_input_is_valid(t.slash_sold_at_iso, 'timestamp without time zone')
            THEN t.slash_sold_at_iso::timestamp
            ELSE NULL
        END AS clean_sold_at,
        CASE
            WHEN pg_input_is_valid(t.unit_price_token, 'numeric')
            THEN t.unit_price_token::numeric
            ELSE NULL
        END AS clean_unit_price,
        CASE
            WHEN nullif(btrim(t.discount), '') IS NULL THEN 0::numeric
            WHEN pg_input_is_valid(t.discount_token, 'numeric')
            THEN t.discount_token::numeric
            ELSE NULL
        END AS clean_discount,
        CASE
            WHEN pg_input_is_valid(t.line_total_token, 'numeric')
            THEN t.line_total_token::numeric
            ELSE NULL
        END AS clean_line_total,
        CASE
            WHEN pg_input_is_valid(
                btrim(t.updated_at),
                'timestamp without time zone'
            )
            THEN btrim(t.updated_at)::timestamp
            ELSE NULL
        END AS clean_updated_at
    FROM tokens t
)
SELECT
    typed.*,
    concat_ws(
        '; ',
        CASE
            WHEN clean_receipt IS NULL OR clean_receipt = ''
            THEN 'receipt_no is missing'
        END,
        CASE
            WHEN clean_line IS NULL OR clean_line < 1
            THEN 'line_no is invalid'
        END,
        CASE
            WHEN clean_sold_at IS NULL THEN 'sold_at is invalid'
        END,
        CASE
            WHEN clean_branch IS NULL OR clean_branch = ''
            THEN 'branch_code is missing'
        END,
        CASE
            WHEN clean_branch IS NOT NULL
             AND clean_branch <> ''
             AND NOT EXISTS (
                 SELECT 1
                 FROM stg.stg_branches b
                 WHERE upper(btrim(b.branch_code)) = clean_branch
             )
            THEN 'branch_code is not valid'
        END,
        CASE
            WHEN clean_product IS NULL OR clean_product = ''
            THEN 'product_code is missing'
        END,
        CASE
            WHEN clean_product IS NOT NULL
             AND clean_product <> ''
             AND NOT EXISTS (
                 SELECT 1
                 FROM :products_input p
                 WHERE upper(btrim(p.product_code)) = clean_product
             )
            THEN 'product_code is not valid'
        END,
        CASE
            WHEN clean_txn IS NULL OR clean_txn NOT IN ('SALE', 'REFUND')
            THEN 'txn_type is invalid'
        END,
        CASE
            WHEN clean_quantity IS NULL OR clean_quantity <= 0
            THEN 'quantity is invalid'
        END,
        CASE
            WHEN clean_unit_price IS NULL OR clean_unit_price <= 0
            THEN 'unit_price is invalid'
        END,
        CASE
            WHEN clean_discount IS NULL OR clean_discount < 0
            THEN 'discount is invalid'
        END,
        CASE
            WHEN clean_line_total IS NULL OR clean_line_total <= 0
            THEN 'line_total is invalid'
        END,
        CASE
            WHEN clean_quantity IS NOT NULL
             AND clean_unit_price IS NOT NULL
             AND clean_discount IS NOT NULL
             AND clean_line_total IS NOT NULL
             AND abs(
                 clean_line_total
                 - (clean_quantity * clean_unit_price - clean_discount)
             ) > 0.01
            THEN 'line_total does not match quantity, price, and discount'
        END,
        CASE
            WHEN clean_updated_at IS NULL THEN 'updated_at is invalid'
        END,
        CASE
            WHEN clean_payment IS NULL
              OR clean_payment NOT IN ('CASH', 'GCASH', 'CARD')
            THEN 'payment_method is invalid'
        END
    ) AS reject_reason
FROM typed;
\unset sales_input
\unset event_partition
\unset products_input

\if :{?sales_batch_input}
    -- The calling CDC script consumes the candidates before its own COMMIT.
\else
INSERT INTO rej.rejected_rows (
    source_table,
    source_row_key,
    reason,
    raw_row
)
SELECT
    'src.sales',
    concat(clean_receipt, '|', clean_line),
    reject_reason,
    jsonb_build_object(
        'receipt_no', receipt_no,
        'line_no', line_no,
        'sold_at', sold_at,
        'branch_code', branch_code,
        'product_code', product_code,
        'customer_id', customer_id,
        'txn_type', txn_type,
        'quantity', quantity,
        'unit_price', unit_price,
        'discount', discount,
        'line_total', line_total,
        'payment_method', payment_method,
        'updated_at', updated_at
    )
FROM session1_sales_candidates
WHERE reject_reason <> '';

INSERT INTO int.int_sales (
    receipt_no,
    line_no,
    sold_at,
    branch_code,
    product_code,
    customer_id,
    txn_type,
    quantity,
    unit_price,
    discount_amount,
    line_amount,
    payment_method,
    source_updated_at
)
SELECT
    clean_receipt,
    clean_line,
    clean_sold_at,
    clean_branch,
    clean_product,
    clean_customer,
    clean_txn,
    clean_quantity,
    clean_unit_price::numeric(10,2),
    clean_discount::numeric(10,2),
    clean_line_total::numeric(12,2),
    clean_payment,
    clean_updated_at
FROM session1_sales_candidates
WHERE reject_reason = ''
ON CONFLICT (receipt_no, line_no) DO UPDATE
SET sold_at = EXCLUDED.sold_at,
    branch_code = EXCLUDED.branch_code,
    product_code = EXCLUDED.product_code,
    customer_id = EXCLUDED.customer_id,
    txn_type = EXCLUDED.txn_type,
    quantity = EXCLUDED.quantity,
    unit_price = EXCLUDED.unit_price,
    discount_amount = EXCLUDED.discount_amount,
    line_amount = EXCLUDED.line_amount,
    payment_method = EXCLUDED.payment_method,
    source_updated_at = EXCLUDED.source_updated_at;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'sales:exact_duplicate_rows_removed',
    (SELECT count(*) FROM stg.stg_sales)
    - (SELECT count(*) FROM (SELECT DISTINCT * FROM stg.stg_sales) d);

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'sales:conflicting_copy_rows_removed',
    (SELECT count(*) FROM (SELECT DISTINCT * FROM stg.stg_sales) d)
    - (SELECT count(*) FROM session1_sales_candidates);

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'sales:code_or_case_normalized',
    count(*) FILTER (
        WHERE receipt_no IS DISTINCT FROM clean_receipt
           OR branch_code IS DISTINCT FROM clean_branch
           OR product_code IS DISTINCT FROM clean_product
           OR txn_type IS DISTINCT FROM clean_txn
           OR payment_method IS DISTINCT FROM clean_payment
           OR (
               nullif(btrim(customer_id), '') IS NOT NULL
               AND customer_id IS DISTINCT FROM clean_customer
           )
    )
FROM session1_sales_candidates;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'sales:dates_standardized',
    count(*) FILTER (
        WHERE clean_sold_at IS NOT NULL
          AND btrim(sold_at) <>
              to_char(clean_sold_at, 'YYYY-MM-DD HH24:MI:SS')
    )
FROM session1_sales_candidates;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'sales:blank_discounts_defaulted_to_zero',
    count(*) FILTER (
        WHERE nullif(btrim(discount), '') IS NULL
    )
FROM session1_sales_candidates;

INSERT INTO audit.cleaning_rule_stats (rule_name, rows_touched)
SELECT
    'sales:rows_rejected',
    count(*)
FROM session1_sales_candidates
WHERE reject_reason <> '';

COMMIT;
\endif


-- Verification queries (run separately after this file succeeds):
-- Checks how many sales rows were staged, cleaned, and rejected.
-- Reviews the cleaning-rule counts and reject reasons to understand what
-- the cleaning step changed or set aside.
/*
SELECT
(SELECT count(*) FROM stg.stg_sales) AS staged_rows,
(SELECT count(*) FROM int.int_sales) AS clean_rows,
(SELECT count(*) FROM rej.rejected_rows
WHERE source_table = 'src.sales') AS rejected_rows;

SELECT rule_name, rows_touched
FROM audit.cleaning_rule_stats
ORDER BY rule_name;

SELECT reason, count(*) AS rejected_rows
FROM rej.rejected_rows
WHERE source_table = 'src.sales'
GROUP BY reason
ORDER BY reason;
*/