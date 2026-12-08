-- File 05: detect schema drift, stage order_channel, then apply by updated_at.
\set ON_ERROR_STOP on
BEGIN;
LOCK TABLE audit.load_watermarks IN SHARE ROW EXCLUSIVE MODE;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM audit.watermark_sales_batches WHERE watermark_after >= '2026-05-16') THEN
        RAISE EXCEPTION 'Complete the file 04 product and sales checkpoint first';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='src'
                   AND table_name='sales' AND column_name='order_channel' AND data_type='text') THEN
        RAISE EXCEPTION 'Expected source file 05 order_channel text column is missing';
    END IF;
    IF EXISTS (SELECT column_name, data_type FROM information_schema.columns
               WHERE table_schema='src' AND table_name='sales' AND column_name <> 'order_channel'
               EXCEPT SELECT column_name, data_type FROM information_schema.columns
                      WHERE table_schema='stg' AND table_name='stg_sales')
       OR EXISTS (SELECT column_name, data_type FROM information_schema.columns
                  WHERE table_schema='stg' AND table_name='stg_sales'
                  EXCEPT SELECT column_name, data_type FROM information_schema.columns
                         WHERE table_schema='src' AND table_name='sales') THEN
        RAISE EXCEPTION 'Unexpected source shape beyond the known order_channel change';
    END IF;
END $$;
SELECT 'new source column' AS drift, c.column_name, c.data_type
FROM information_schema.columns c WHERE c.table_schema='src' AND c.table_name='sales'
AND NOT EXISTS (SELECT 1 FROM information_schema.columns s WHERE s.table_schema='stg'
                AND s.table_name='stg_sales' AND s.column_name=c.column_name);

CREATE TABLE IF NOT EXISTS stg.stg_sales_channel_delta (LIKE stg.stg_sales, order_channel text);
TRUNCATE stg.stg_sales_channel_delta;
INSERT INTO stg.stg_sales_channel_delta (receipt_no,line_no,sold_at,branch_code,product_code,customer_id,
    txn_type,quantity,unit_price,discount,line_total,payment_method,updated_at,order_channel)
SELECT receipt_no,line_no,sold_at,branch_code,product_code,customer_id,
       txn_type,quantity,unit_price,discount,line_total,payment_method,updated_at,order_channel
FROM src.sales WHERE btrim(updated_at) >= '2026-05-18';
SELECT order_channel,count(*) AS staged_rows FROM stg.stg_sales_channel_delta GROUP BY order_channel ORDER BY order_channel;
COMMIT;

\set sales_watermark_input stg.stg_sales_channel_delta
\ir 01_watermark_load.sql
\unset sales_watermark_input

SELECT f.receipt_no,f.sold_at,f.source_updated_at,f.order_channel,p.product_code,p.unit_price AS as_of_price,
       f.unit_price AS sale_unit_price,p.valid_from,p.valid_to,p.is_current
FROM mart.fct_sales f JOIN mart.dim_product p USING (product_key)
WHERE f.source_updated_at >= '2026-05-18' AND f.sold_at < '2026-05-15' ORDER BY f.receipt_no,f.line_no;
SELECT count(*) FILTER (WHERE order_channel IS NULL) AS facts_without_source_channel,
       count(*) FILTER (WHERE order_channel IS NOT NULL) AS facts_with_channel
FROM mart.fct_sales;
