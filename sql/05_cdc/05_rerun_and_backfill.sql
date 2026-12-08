-- File 06: fill missing receipt lines for March 17 only, preserving live CDC
-- changes and tombstones. Do not move the live watermark or the log's LSN.
\set ON_ERROR_STOP on
BEGIN;
LOCK TABLE audit.load_watermarks IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE mart.fct_sales IN SHARE ROW EXCLUSIVE MODE;
\ir _sales_voids.sql
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM audit.watermark_sales_batches WHERE watermark_after >= '2026-05-19') THEN
        RAISE EXCEPTION 'Finish file 05 before the March 17 re-extract';
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS stg.stg_sales_reextract_20260317 (LIKE stg.stg_sales);
TRUNCATE stg.stg_sales_reextract_20260317;
INSERT INTO stg.stg_sales_reextract_20260317 (receipt_no,line_no,sold_at,branch_code,product_code,customer_id,
    txn_type,quantity,unit_price,discount,line_total,payment_method,updated_at)
SELECT receipt_no,line_no,sold_at,branch_code,product_code,customer_id,
       txn_type,quantity,unit_price,discount,line_total,payment_method,updated_at
FROM src.sales_reextract_20260317;
\set sales_batch_input stg.stg_sales_reextract_20260317
\set sales_products_input stg.stg_product_cdc
\ir ../02_intermediate/01_clean_sales.sql
\unset sales_batch_input
\unset sales_products_input

CREATE TEMP TABLE backfill_before ON COMMIT DROP AS
SELECT sold_at::date AS sale_day,count(*) AS lines,sum(line_amount) AS pesos
FROM mart.fct_sales GROUP BY sold_at::date;

CREATE TEMP TABLE backfill_candidates ON COMMIT DROP AS
SELECT c.*,
       CASE WHEN c.reject_reason <> '' THEN 'invalid'
            WHEN v.receipt_no IS NOT NULL THEN 'voided'
            WHEN f.sales_key IS NOT NULL THEN 'existing'
            ELSE 'missing' END AS disposition,
       d.date_key,d.term_key,b.branch_key,coalesce(u.customer_key,-1) AS customer_key,p.product_key,p.matches
FROM session1_sales_candidates c
LEFT JOIN audit.sales_voids v ON v.receipt_no=c.clean_receipt AND v.line_no=c.clean_line
LEFT JOIN mart.fct_sales f ON f.receipt_no=c.clean_receipt AND f.line_no=c.clean_line
LEFT JOIN shared.dim_date d ON d.full_date=c.clean_sold_at::date
LEFT JOIN mart.dim_branch b ON b.branch_code=c.clean_branch
LEFT JOIN mart.dim_customer u ON u.customer_id=c.clean_customer
LEFT JOIN LATERAL (
    SELECT min(product_key) AS product_key,count(*) AS matches FROM mart.dim_product p
    WHERE p.product_code=c.clean_product AND c.clean_sold_at>=p.valid_from AND c.clean_sold_at<p.valid_to
) p ON true;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM backfill_candidates)
       OR EXISTS (SELECT 1 FROM backfill_candidates WHERE clean_sold_at::date IS DISTINCT FROM DATE '2026-03-17') THEN
        RAISE EXCEPTION 'Empty re-extract or a row has a date outside March 17, 2026';
    END IF;
    IF EXISTS (SELECT 1 FROM backfill_candidates WHERE disposition='invalid' OR
               (disposition='missing' AND (date_key IS NULL OR branch_key IS NULL OR matches<>1))) THEN
        RAISE EXCEPTION 'Invalid backfill row or missing as-of lookup; no backfill was written';
    END IF;
END $$;

CREATE TEMP TABLE backfill_written ON COMMIT DROP AS
WITH inserted AS (
    INSERT INTO mart.fct_sales (receipt_no,line_no,sold_at,date_key,term_key,branch_key,product_key,customer_key,
        txn_type,payment_method,quantity,unit_price,discount_amount,line_amount,source_updated_at)
    SELECT clean_receipt,clean_line,clean_sold_at,date_key,term_key,branch_key,product_key,customer_key,
           clean_txn,clean_payment,clean_quantity,clean_unit_price,clean_discount,clean_line_total,clean_updated_at
    FROM backfill_candidates WHERE disposition='missing'
    RETURNING receipt_no,line_no,line_amount
) SELECT * FROM inserted;

CREATE TEMP TABLE backfill_after ON COMMIT DROP AS
SELECT sold_at::date AS sale_day,count(*) AS lines,sum(line_amount) AS pesos
FROM mart.fct_sales GROUP BY sold_at::date;
CREATE TEMP TABLE backfill_other_changes ON COMMIT DROP AS
SELECT coalesce(b.sale_day,a.sale_day) AS sale_day
FROM backfill_before b FULL JOIN backfill_after a USING (sale_day)
WHERE coalesce(b.sale_day,a.sale_day) <> DATE '2026-03-17' AND (b.lines,b.pesos) IS DISTINCT FROM (a.lines,a.pesos);

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM backfill_other_changes)
       OR EXISTS (SELECT 1 FROM audit.sales_voids v JOIN mart.fct_sales f USING (receipt_no,line_no)) THEN
        RAISE EXCEPTION 'Unexpected other-day change or resurrected void';
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS audit.sales_backfill_batches (
    batch_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    rows_read bigint NOT NULL, earlier_copies bigint NOT NULL, existing_rows bigint NOT NULL, voided_rows bigint NOT NULL,
    inserted_rows bigint NOT NULL, lines_before bigint NOT NULL, lines_after bigint NOT NULL,
    pesos_before numeric NOT NULL, pesos_after numeric NOT NULL, inserted_pesos numeric NOT NULL, other_days_changed bigint NOT NULL,
    CHECK (rows_read=earlier_copies+existing_rows+voided_rows+inserted_rows),
    CHECK (lines_after=lines_before+inserted_rows), CHECK (pesos_after=pesos_before+inserted_pesos), CHECK (other_days_changed=0)
);
INSERT INTO audit.sales_backfill_batches (rows_read,earlier_copies,existing_rows,voided_rows,inserted_rows,
    lines_before,lines_after,pesos_before,pesos_after,inserted_pesos,other_days_changed)
SELECT raw.n,raw.n-stats.candidates,stats.existing_rows,stats.voided_rows,w.n,
       coalesce(b.lines,0),coalesce(a.lines,0),coalesce(b.pesos,0),coalesce(a.pesos,0),w.pesos,
       (SELECT count(*) FROM backfill_other_changes)
FROM (SELECT DATE '2026-03-17' AS sale_day) target
LEFT JOIN backfill_before b USING (sale_day) LEFT JOIN backfill_after a USING (sale_day)
CROSS JOIN (SELECT count(*) AS n FROM stg.stg_sales_reextract_20260317) raw
CROSS JOIN (SELECT count(*) AS candidates,count(*) FILTER (WHERE disposition='existing') AS existing_rows,
                   count(*) FILTER (WHERE disposition='voided') AS voided_rows FROM backfill_candidates) stats
CROSS JOIN (SELECT count(*) AS n,coalesce(sum(line_amount),0) AS pesos FROM backfill_written) w
RETURNING *;
COMMIT;
