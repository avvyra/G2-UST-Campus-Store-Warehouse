-- Session 2: watermark CDC for the table extracts (files 02, 04 and 05).
-- Run only after the Session 1 fact load and after recording its watermark.
-- Do not refresh the Session 1 staging snapshot or rerun its full fact load.
\set ON_ERROR_STOP on
\if :{?sales_watermark_input}
    \set watermark_input :sales_watermark_input
\else
    \set watermark_input src.sales
\endif
BEGIN;

CREATE TABLE IF NOT EXISTS audit.watermark_sales_batches (
    batch_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ran_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    watermark_before timestamp NOT NULL,
    watermark_after timestamp NOT NULL,
    rows_read bigint NOT NULL,
    inserted_rows bigint NOT NULL,
    updated_rows bigint NOT NULL,
    rejected_rows bigint NOT NULL,
    exact_duplicates bigint NOT NULL,
    older_versions bigint NOT NULL,
    facts_before bigint NOT NULL,
    facts_after bigint NOT NULL,
    pesos_before numeric NOT NULL,
    pesos_after numeric NOT NULL,
    inserted_pesos numeric NOT NULL,
    correction_delta_pesos numeric NOT NULL,
    CHECK (watermark_after >= watermark_before),
    CHECK (rows_read = inserted_rows + updated_rows + rejected_rows + exact_duplicates + older_versions),
    CHECK (facts_after = facts_before + inserted_rows),
    CHECK (pesos_after = pesos_before + inserted_pesos + correction_delta_pesos)
);

CREATE TABLE IF NOT EXISTS rej.watermark_sales (
    reject_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    batch_id bigint NOT NULL REFERENCES audit.watermark_sales_batches,
    raw_row jsonb NOT NULL,
    reason text NOT NULL
);

-- Keep the initial checkpoint unchanged. Lock the CDC checkpoint across read,
-- write, and audit; another run cannot pick up the same interval in parallel.
LOCK TABLE audit.load_watermarks IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE mart.fct_sales IN SHARE ROW EXCLUSIVE MODE;
\ir _sales_voids.sql
-- Older extracts omit this optional new attribute; their values remain NULL.
ALTER TABLE mart.fct_sales ADD COLUMN IF NOT EXISTS order_channel text;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM audit.load_watermarks WHERE load_name = 'session1_initial_load')
       OR NOT EXISTS (SELECT 1 FROM mart.fct_sales)
       OR NOT EXISTS (SELECT 1 FROM mart.dim_customer WHERE customer_key = -1 AND customer_type = 'UNKNOWN')
    THEN
        RAISE EXCEPTION 'Finish the Session 1 baseline and verify its watermark before running file 02 CDC';
    END IF;
    -- The source contract guarantees a timestamp. Stop rather than silently
    -- skip a row that cannot be assigned to a watermark interval.
    IF EXISTS (
        SELECT 1 FROM src.sales
        WHERE btrim(updated_at) IS NULL
           OR btrim(updated_at) !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$'
           OR NOT pg_input_is_valid(btrim(updated_at), 'timestamp without time zone')
    ) THEN
        RAISE EXCEPTION 'Invalid src.sales.updated_at: watermark did not advance';
    END IF;
END $$;

INSERT INTO audit.load_watermarks (load_name, watermark_at)
SELECT 'session2_sales_watermark', watermark_at
FROM audit.load_watermarks
WHERE load_name = 'session1_initial_load'
ON CONFLICT (load_name) DO NOTHING;

CREATE TEMP TABLE cdc_before ON COMMIT DROP AS
SELECT w.watermark_at, f.fact_count, f.pesos
FROM audit.load_watermarks w
CROSS JOIN (SELECT count(*) AS fact_count, coalesce(sum(line_amount), 0) AS pesos FROM mart.fct_sales) f
WHERE w.load_name = 'session2_sales_watermark';

-- Stage only new source versions; keep raw strings until the reused cleaner.
CREATE TEMP TABLE cdc_sales_raw ON COMMIT DROP AS
SELECT s.receipt_no, s.line_no, s.sold_at, s.branch_code, s.product_code, s.customer_id,
       s.txn_type, s.quantity, s.unit_price, s.discount, s.line_total, s.payment_method, s.updated_at,
       to_jsonb(s) ->> 'order_channel' AS order_channel
FROM :watermark_input s CROSS JOIN cdc_before b
WHERE btrim(s.updated_at)::timestamp > b.watermark_at;
\unset watermark_input

SELECT to_regclass('stg.stg_product_cdc') IS NOT NULL AS has_cdc_products \gset
\if :has_cdc_products
    \set sales_products_input stg.stg_product_cdc
\endif
\set sales_batch_input pg_temp.cdc_sales_raw
\ir ../02_intermediate/01_clean_sales.sql
\unset sales_batch_input
\unset sales_products_input

-- Snapshot rows cannot prove that a void was reversed. Only a subsequent
-- explicit change-log insert can reopen a tombstoned receipt line.
UPDATE session1_sales_candidates c SET reject_reason = 'receipt line was voided by change log'
FROM audit.sales_voids v WHERE v.receipt_no = c.clean_receipt AND v.line_no = c.clean_line
  AND c.reject_reason = '';

CREATE TEMP TABLE cdc_resolved ON COMMIT DROP AS
SELECT c.clean_receipt AS receipt_no, c.clean_line AS line_no, c.clean_sold_at AS sold_at,
       d.date_key, d.term_key, b.branch_key, p.product_key, p.match_count,
       coalesce(customer.customer_key, -1) AS customer_key,
       c.clean_txn AS txn_type, c.clean_payment AS payment_method,
       c.clean_quantity AS quantity, c.clean_unit_price AS unit_price,
       c.clean_discount AS discount_amount, c.clean_line_total::numeric(12,2) AS line_amount,
       c.clean_updated_at AS source_updated_at, nullif(upper(btrim(c.order_channel)), '') AS order_channel,
       f.sales_key AS previous_sales_key,
       f.source_updated_at AS previous_updated_at, f.line_amount AS previous_amount
FROM session1_sales_candidates c
LEFT JOIN shared.dim_date d ON d.full_date = c.clean_sold_at::date
LEFT JOIN mart.dim_branch b ON b.branch_code = c.clean_branch
LEFT JOIN LATERAL (
    SELECT min(dp.product_key) AS product_key, count(*) AS match_count
    FROM mart.dim_product dp
    WHERE dp.product_code = c.clean_product
      AND c.clean_sold_at >= dp.valid_from AND c.clean_sold_at < dp.valid_to
) p ON true
LEFT JOIN mart.dim_customer customer ON customer.customer_id = c.clean_customer
LEFT JOIN mart.fct_sales f ON f.receipt_no = c.clean_receipt AND f.line_no = c.clean_line
WHERE c.reject_reason = '';

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM cdc_resolved WHERE date_key IS NULL OR branch_key IS NULL OR match_count <> 1) THEN
        RAISE EXCEPTION 'CDC date, branch or as-of product lookup failed; facts and watermark unchanged';
    END IF;
    IF EXISTS (SELECT 1 FROM cdc_resolved WHERE previous_updated_at >= source_updated_at) THEN
        RAISE EXCEPTION 'CDC checkpoint is behind an existing fact version; facts and watermark unchanged';
    END IF;
END $$;

-- RETURNING is the list of writes that actually happened, matched to the
-- pre-upsert keys so the audit can distinguish inserts from corrections.
CREATE TEMP TABLE cdc_written ON COMMIT DROP AS
WITH written AS (
    INSERT INTO mart.fct_sales (
        receipt_no, line_no, sold_at, date_key, term_key, branch_key, product_key, customer_key,
        txn_type, payment_method, quantity, unit_price, discount_amount, line_amount, source_updated_at, order_channel
    ) SELECT receipt_no, line_no, sold_at, date_key, term_key, branch_key, product_key, customer_key,
             txn_type, payment_method, quantity, unit_price, discount_amount, line_amount, source_updated_at, order_channel
      FROM cdc_resolved
    ON CONFLICT (receipt_no, line_no) DO UPDATE SET
        sold_at = EXCLUDED.sold_at, date_key = EXCLUDED.date_key, term_key = EXCLUDED.term_key,
        branch_key = EXCLUDED.branch_key, product_key = EXCLUDED.product_key, customer_key = EXCLUDED.customer_key,
        txn_type = EXCLUDED.txn_type, payment_method = EXCLUDED.payment_method, quantity = EXCLUDED.quantity,
        unit_price = EXCLUDED.unit_price, discount_amount = EXCLUDED.discount_amount,
        line_amount = EXCLUDED.line_amount, source_updated_at = EXCLUDED.source_updated_at,
        order_channel = coalesce(EXCLUDED.order_channel, mart.fct_sales.order_channel)
    RETURNING receipt_no, line_no, line_amount
)
SELECT w.*, r.previous_sales_key, r.previous_amount
FROM written w JOIN cdc_resolved r USING (receipt_no, line_no);

CREATE TEMP TABLE cdc_audit_result ON COMMIT PRESERVE ROWS AS
WITH raw AS (
    SELECT count(*) AS rows_read, max(btrim(updated_at)::timestamp) AS newest FROM cdc_sales_raw
), exact_rows AS (
    SELECT count(*) AS n FROM (SELECT DISTINCT * FROM cdc_sales_raw) s
), candidates AS (
    SELECT count(*) AS n, count(*) FILTER (WHERE reject_reason <> '') AS rejected FROM session1_sales_candidates
), writes AS (
    SELECT count(*) FILTER (WHERE previous_sales_key IS NULL) AS inserted,
           count(*) FILTER (WHERE previous_sales_key IS NOT NULL) AS updated,
           coalesce(sum(line_amount) FILTER (WHERE previous_sales_key IS NULL), 0) AS inserted_pesos,
           coalesce(sum(line_amount - previous_amount) FILTER (WHERE previous_sales_key IS NOT NULL), 0) AS correction_delta
    FROM cdc_written
), totals AS (
    SELECT count(*) AS facts_after, coalesce(sum(line_amount), 0) AS pesos_after FROM mart.fct_sales
), saved AS (
    INSERT INTO audit.watermark_sales_batches (
        watermark_before, watermark_after, rows_read, inserted_rows, updated_rows, rejected_rows,
        exact_duplicates, older_versions, facts_before, facts_after, pesos_before, pesos_after,
        inserted_pesos, correction_delta_pesos
    )
    SELECT b.watermark_at, coalesce(raw.newest, b.watermark_at), raw.rows_read,
           w.inserted, w.updated, c.rejected, raw.rows_read - e.n, e.n - c.n,
           b.fact_count, t.facts_after, b.pesos, t.pesos_after, w.inserted_pesos, w.correction_delta
    FROM cdc_before b CROSS JOIN raw CROSS JOIN exact_rows e CROSS JOIN candidates c
    CROSS JOIN writes w CROSS JOIN totals t
    RETURNING *
)
SELECT * FROM saved;

INSERT INTO rej.watermark_sales (batch_id, raw_row, reason)
SELECT a.batch_id,
       to_jsonb(ROW(c.receipt_no, c.line_no, c.sold_at, c.branch_code, c.product_code, c.customer_id,
                    c.txn_type, c.quantity, c.unit_price, c.discount, c.line_total, c.payment_method, c.updated_at)::stg.stg_sales)
           || jsonb_strip_nulls(jsonb_build_object('order_channel', c.order_channel)),
       c.reject_reason
FROM session1_sales_candidates c CROSS JOIN cdc_audit_result a
WHERE c.reject_reason <> '';

UPDATE audit.load_watermarks w
SET watermark_at = a.watermark_after, loaded_at = clock_timestamp()
FROM cdc_audit_result a
WHERE w.load_name = 'session2_sales_watermark' AND w.watermark_at < a.watermark_after;

COMMIT;
SELECT * FROM cdc_audit_result;
DROP TABLE cdc_audit_result;
