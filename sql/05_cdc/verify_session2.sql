-- Final content fingerprint: compare between two full builds from fresh DBs.
-- No fact DELETE or other mutation occurs here.
\set ON_ERROR_STOP on
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM audit.sales_voids JOIN mart.fct_sales USING (receipt_no,line_no)) THEN
        RAISE EXCEPTION 'A deleted line was resurrected';
    END IF;
    IF EXISTS (SELECT 1 FROM mart.fct_sales f JOIN mart.dim_product p USING (product_key)
               WHERE f.sold_at < p.valid_from OR f.sold_at >= p.valid_to) THEN
        RAISE EXCEPTION 'A fact points to the wrong product price period';
    END IF;
    IF (SELECT last_lsn FROM audit.sales_log_checkpoint) IS DISTINCT FROM (SELECT max(lsn) FROM audit.sales_log_events) THEN
        RAISE EXCEPTION 'Change-log checkpoint does not match applied events';
    END IF;
END $$;
WITH by_line AS (
    SELECT n.receipt_no,n.line_no,n.sold_at,n.net_sales,n.net_units,f.unit_price,f.discount_amount,
           n.txn_type,f.payment_method,f.order_channel,f.source_updated_at,
           p.product_code,p.valid_from AS product_valid_from,p.valid_to AS product_valid_to,p.unit_price AS dimension_price,
           b.branch_code,d.full_date,t.term_code,c.customer_id
    FROM mart.v_net_sales n JOIN mart.fct_sales f USING (sales_key) JOIN mart.dim_product p ON p.product_key=n.product_key
    JOIN mart.dim_branch b ON b.branch_key=n.branch_key JOIN shared.dim_date d ON d.date_key=n.date_key
    JOIN shared.dim_term t ON t.term_key=n.term_key JOIN mart.dim_customer c ON c.customer_key=n.customer_key
)
SELECT count(*) AS final_facts, sum(net_sales) AS final_net_sales,
       md5(string_agg(to_jsonb(by_line)::text,E'\n' ORDER BY receipt_no,line_no)) AS fact_content_digest,
       (SELECT count(*) FROM mart.dim_product) AS product_versions,
       (SELECT md5(string_agg((to_jsonb(p) - 'product_key')::text,E'\n' ORDER BY product_code,valid_from)) FROM mart.dim_product p) AS product_history_digest,
       (SELECT count(*) FROM audit.sales_voids) AS deleted_keys_preserved,
       (SELECT md5(string_agg(to_jsonb(v)::text,E'\n' ORDER BY receipt_no,line_no)) FROM audit.sales_voids v) AS void_key_digest,
       (SELECT last_lsn FROM audit.sales_log_checkpoint) AS last_lsn,
       (SELECT watermark_at FROM audit.load_watermarks WHERE load_name='session2_sales_watermark') AS last_watermark
FROM by_line;
