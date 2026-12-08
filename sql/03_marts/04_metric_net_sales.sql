-- Governed net sales: one signed, post-discount value per live receipt line.
-- Rejected and voided lines are absent from the fact. Other queries sum this
-- view's net_sales rather than reimplementing refund logic.
\set ON_ERROR_STOP on
CREATE OR REPLACE VIEW mart.v_net_sales WITH (security_invoker = true) AS
SELECT sales_key,receipt_no,line_no,date_key,term_key,branch_key,product_key,customer_key,
       sold_at,txn_type,quantity,
       CASE txn_type WHEN 'REFUND' THEN -quantity ELSE quantity END AS net_units,
       CASE txn_type WHEN 'REFUND' THEN -line_amount ELSE line_amount END AS net_sales
FROM mart.fct_sales;

CREATE OR REPLACE VIEW mart.v_branch_month_term_sales WITH (security_invoker = true) AS
SELECT n.branch_key,date_trunc('month',d.full_date)::date AS month_start,
       n.term_key,sum(n.net_sales) AS term_slice_sales,
       min(d.full_date) AS first_sale_date,max(d.full_date) AS last_sale_date
FROM mart.v_net_sales n JOIN shared.dim_date d USING (date_key)
GROUP BY n.branch_key,date_trunc('month',d.full_date)::date,n.term_key;
