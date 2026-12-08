-- Full Session 2 source pipeline, once per fresh database. Build a second
-- empty database with this same script to prove clean replay equivalence.
\set ON_ERROR_STOP on
\ir run_file02_demo.sql

\echo === File 03: a line that will be deleted, before the log ===
SELECT receipt_no,line_no,line_amount FROM mart.fct_sales
WHERE receipt_no='CNT-CARP-20260506-0005' AND line_no=1;
\ir ../../source/03_change_log_may08_to_14.sql
\ir 02_change_log_load.sql
\echo === Deleted rows excluded; newest update on a repeatedly changed line ===
SELECT v.receipt_no,v.line_no,v.void_lsn,f.sales_key IS NULL AS absent_from_fact
FROM audit.sales_voids v LEFT JOIN mart.fct_sales f USING (receipt_no,line_no) ORDER BY void_lsn;
SELECT receipt_no,line_no,quantity,line_amount FROM mart.fct_sales WHERE receipt_no='BKS-QPAV-20260509-0003' AND line_no=1;
\echo === Replay loader only: no new LSNs ===
\ir 02_change_log_load.sql

\echo === File 04: product history, then new sales ===
\ir ../../source/04_price_change_may15.sql
\ir 03_scd2_product_price.sql
SELECT product_code,product_key,unit_price,valid_from,valid_to,is_current
FROM mart.dim_product WHERE product_code IN ('CN-0001','CN-0012','BK-0003') ORDER BY product_code,valid_from;
SELECT p.product_key,p.unit_price,count(*) AS fact_lines,min(f.sold_at) AS first_sale,max(f.sold_at) AS last_sale
FROM mart.fct_sales f JOIN mart.dim_product p USING (product_key)
WHERE p.product_code='CN-0001' GROUP BY p.product_key,p.unit_price ORDER BY first_sale;

\echo === File 05: detect new column and prove late sales use old prices ===
\ir ../../source/05_late_sales_and_new_column_may19.sql
\ir 04_late_data_and_new_column.sql
SELECT table_schema,table_name,column_name,data_type FROM information_schema.columns
WHERE column_name='order_channel' AND (table_schema,table_name) IN
    (('src','sales'),('stg','stg_sales_channel_delta'),('mart','fct_sales')) ORDER BY table_schema;

\echo === File 06: backfill target day, then replay the loader ===
\ir ../../source/06_reextract_2026-03-17.sql
\ir 05_rerun_and_backfill.sql
\ir 05_rerun_and_backfill.sql
\ir ../03_marts/04_metric_net_sales.sql
\ir verify_session2.sql
