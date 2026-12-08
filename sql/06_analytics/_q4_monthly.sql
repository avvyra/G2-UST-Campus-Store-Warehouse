-- Shared Q4 monthly query. Its input has one row per branch/month/term.
-- The before/after plan script substitutes the matching materialized summary.
\if :{?month_input}
\else
    \set month_input mart.v_branch_month_term_sales
\endif
\if :{?plan_prefix}
\else
    \set plan_prefix ''
\endif
:plan_prefix
WITH limits AS (
    SELECT min(first_sale_date) AS first_day,max(last_sale_date) AS last_day FROM :month_input
), month_terms AS (
    SELECT DISTINCT date_trunc('month',d.full_date)::date AS month_start,d.term_key
    FROM shared.dim_date d CROSS JOIN limits l
    WHERE d.full_date BETWEEN l.first_day AND l.last_day
), slices AS (
    SELECT b.branch_key,b.branch_code,t.month_start,t.term_key,coalesce(s.term_slice_sales,0) AS slice_sales
    FROM mart.dim_branch b CROSS JOIN month_terms t
    LEFT JOIN :month_input s ON (s.branch_key,s.month_start,s.term_key)=(b.branch_key,t.month_start,t.term_key)
), month_totals AS (
    SELECT branch_key,month_start,sum(slice_sales) AS monthly_sales FROM slices GROUP BY branch_key,month_start
), month_change AS (
    SELECT *,monthly_sales - lag(monthly_sales) OVER (PARTITION BY branch_key ORDER BY month_start) AS change_from_prior_month
    FROM month_totals
)
SELECT s.branch_code,s.month_start,m.monthly_sales,m.change_from_prior_month,t.term_code,s.slice_sales,
       CASE WHEN s.term_key <> -1 THEN sum(s.slice_sales) OVER
           (PARTITION BY s.branch_key,s.term_key ORDER BY s.month_start ROWS UNBOUNDED PRECEDING) END AS term_running_total
FROM slices s JOIN month_change m USING (branch_key,month_start) JOIN shared.dim_term t USING (term_key)
ORDER BY s.branch_code,s.month_start,s.term_key;
\unset month_input
\unset plan_prefix
