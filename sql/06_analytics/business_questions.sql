-- Q1–Q6. All peso sales are read from mart.v_net_sales or an aggregate of it.
\set ON_ERROR_STOP on
\pset pager off
BEGIN;

\echo === Q1: branch type, branch, term, and ROLLUP subtotals ===
CREATE TEMP TABLE q1_rollup ON COMMIT DROP AS
SELECT b.branch_type,b.branch_code,t.term_code,
       GROUPING(b.branch_type,b.branch_code,t.term_code) AS level_mask,
       sum(n.net_sales) AS net_sales
FROM mart.v_net_sales n JOIN mart.dim_branch b USING (branch_key) JOIN shared.dim_term t USING (term_key)
GROUP BY ROLLUP (b.branch_type,b.branch_code,t.term_code);
SELECT coalesce(branch_type,'ALL TYPES') AS branch_type,coalesce(branch_code,'ALL BRANCHES') AS branch_code,
       coalesce(term_code,'ALL TERMS') AS term_code,level_mask,net_sales
FROM q1_rollup ORDER BY branch_type NULLS LAST,branch_code NULLS LAST,term_code NULLS LAST;
SELECT level_mask,sum(net_sales) AS level_total,g.grand_total,sum(net_sales)=g.grand_total AS reconciles
FROM q1_rollup CROSS JOIN (SELECT net_sales AS grand_total FROM q1_rollup WHERE level_mask=7) g
GROUP BY level_mask,g.grand_total ORDER BY level_mask;

\echo === Q2: category and customer type CUBE ===
CREATE TEMP TABLE q2_cube ON COMMIT DROP AS
SELECT p.category,c.customer_type,GROUPING(p.category,c.customer_type) AS level_mask,sum(n.net_sales) AS net_sales
FROM mart.v_net_sales n JOIN mart.dim_product p USING (product_key) JOIN mart.dim_customer c USING (customer_key)
GROUP BY CUBE (p.category,c.customer_type);
SELECT CASE WHEN (level_mask & 2)=2 THEN 'ALL CATEGORIES' ELSE category END AS category,
       CASE WHEN (level_mask & 1)=1 THEN 'ALL TYPES' ELSE customer_type END AS customer_type,
       level_mask,net_sales FROM q2_cube ORDER BY level_mask,category,customer_type;
SELECT level_mask,sum(net_sales) AS level_total,g.grand_total,sum(net_sales)=g.grand_total AS reconciles
FROM q2_cube CROSS JOIN (SELECT net_sales AS grand_total FROM q2_cube WHERE level_mask=3) g
GROUP BY level_mask,g.grand_total ORDER BY level_mask;

\echo === Q3: five products per branch and term (ties break by product code) ===
WITH product_totals AS (
    SELECT b.branch_code,t.term_code,p.product_code,sum(n.net_sales) AS net_sales
    FROM mart.v_net_sales n JOIN mart.dim_branch b USING (branch_key) JOIN shared.dim_term t USING (term_key)
    JOIN mart.dim_product p USING (product_key) GROUP BY b.branch_code,t.term_code,p.product_code
), ranked AS (
    SELECT *,row_number() OVER (PARTITION BY branch_code,term_code ORDER BY net_sales DESC,product_code) AS sales_rank
    FROM product_totals
)
SELECT branch_code,term_code,sales_rank,product_code,net_sales FROM ranked WHERE sales_rank<=5
ORDER BY branch_code,term_code,sales_rank;

\echo === Q4a: previous calendar month and within-term running total ===
-- A month can span two terms or a break. Report one row per term slice;
-- monthly_sales and the prior-month change are the whole branch-month values.
\ir _q4_monthly.sql
\echo === Q4b: canteen 7-calendar-day moving averages; zero for dates without sales ===
WITH coverage AS (
    SELECT min(sold_at)::date AS first_day,max(sold_at)::date AS last_day FROM mart.v_net_sales
), daily AS (
    SELECT branch_key,date_key,sum(net_sales) AS daily_sales FROM mart.v_net_sales GROUP BY branch_key,date_key
), dense AS (
    SELECT b.branch_code,d.full_date,coalesce(s.daily_sales,0) AS daily_sales
    FROM mart.dim_branch b CROSS JOIN shared.dim_date d CROSS JOIN coverage c
    LEFT JOIN daily s ON s.branch_key=b.branch_key AND s.date_key=d.date_key
    WHERE b.branch_type='CANTEEN' AND d.full_date BETWEEN c.first_day AND c.last_day
)
SELECT branch_code,full_date,daily_sales,round(avg(daily_sales) OVER w,2) AS moving_7day_average,
       count(*) OVER w AS days_in_frame
FROM dense WINDOW w AS (PARTITION BY branch_code ORDER BY full_date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW)
ORDER BY branch_code,full_date;

\echo === Q5a: exam versus other in-term selling days (Mon–Sat) ===
WITH coverage AS (
    SELECT min(sold_at)::date AS first_day,max(sold_at)::date AS last_day FROM mart.v_net_sales
), daily_sales AS (
    SELECT n.date_key,sum(n.net_sales) AS net_sales FROM mart.v_net_sales n JOIN mart.dim_branch b USING (branch_key)
    WHERE b.branch_type='CANTEEN' GROUP BY n.date_key
)
SELECT d.is_exam_week,count(*) AS selling_days,round(avg(coalesce(s.net_sales,0)),2) AS average_daily_canteen_net_sales
FROM shared.dim_date d CROSS JOIN coverage c LEFT JOIN daily_sales s USING (date_key)
WHERE d.full_date BETWEEN c.first_day AND c.last_day AND d.term_key<>-1 AND extract(isodow FROM d.full_date)<=6
GROUP BY d.is_exam_week ORDER BY d.is_exam_week DESC;

\echo === Q5b: student spending per matched buyer, by college ===
SELECT co.college_code,count(DISTINCT s.student_id) AS buyers,sum(n.net_sales) AS net_sales,
       round(sum(n.net_sales)/nullif(count(DISTINCT s.student_id),0),2) AS net_sales_per_buyer
FROM mart.v_net_sales n JOIN mart.dim_customer c USING (customer_key)
JOIN shared.dim_student s ON s.student_id=c.student_id AND s.is_current
JOIN shared.dim_program p USING (program_key) JOIN shared.dim_college co USING (college_key)
WHERE c.customer_type='STUDENT' GROUP BY co.college_code ORDER BY net_sales_per_buyer DESC,co.college_code;

\echo === Q6: old and new price periods for the May 15 price changes ===
WITH versions AS (
    SELECT p.*,lag(product_key) OVER w AS prev_key,lag(unit_price) OVER w AS prev_price
    FROM mart.dim_product p WINDOW w AS (PARTITION BY product_code ORDER BY valid_from)
), changed AS (
    SELECT product_code,prev_key,product_key AS new_key FROM versions
    WHERE valid_from::date=DATE '2026-05-15' AND prev_price IS NOT NULL AND unit_price<>prev_price
), selected AS (
    SELECT product_code,prev_key AS product_key,'old' AS price_period FROM changed
    UNION ALL SELECT product_code,new_key,'new' FROM changed
)
SELECT x.product_code,x.price_period,p.unit_price,p.valid_from,p.valid_to,
       coalesce(sum(n.net_units),0) AS net_units_sold,coalesce(sum(n.net_sales),0) AS net_sales
FROM selected x JOIN mart.dim_product p USING (product_key) LEFT JOIN mart.v_net_sales n USING (product_key)
GROUP BY x.product_code,x.price_period,p.unit_price,p.valid_from,p.valid_to
ORDER BY x.product_code,p.valid_from;

\echo === Governed metric evidence: direct total and sum of branch totals ===
SELECT sum(net_sales) AS direct_net_sales FROM mart.v_net_sales;
SELECT sum(branch_net_sales) AS rolled_up_net_sales
FROM (SELECT branch_key,sum(net_sales) AS branch_net_sales FROM mart.v_net_sales GROUP BY branch_key) by_branch;
COMMIT;
