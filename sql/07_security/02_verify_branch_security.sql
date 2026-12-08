-- Run this exact script in separate owner and manager connections.
\set ON_ERROR_STOP on
\pset pager off
SELECT session_user AS login_role,current_user AS effective_role,
       row_security_active('mart.fct_sales') AS rls_active;
SELECT count(*) AS visible_fact_rows FROM mart.fct_sales;
SELECT b.branch_code,count(*) AS lines,sum(n.net_sales) AS net_sales
FROM mart.v_net_sales n JOIN mart.dim_branch b USING (branch_key)
GROUP BY b.branch_code ORDER BY b.branch_code;
SELECT count(*) AS visible_metric_rows FROM mart.v_net_sales;

DO $$
DECLARE assigned_branch integer;
BEGIN
    IF session_user IN ('campus_mgr_bks_main','campus_mgr_cnt_tyk') THEN
        assigned_branch := access_ctl.my_branch_key();
        IF NOT row_security_active('mart.fct_sales') OR assigned_branch IS NULL
           OR NOT EXISTS (SELECT 1 FROM mart.fct_sales WHERE branch_key=assigned_branch)
           OR EXISTS (SELECT 1 FROM mart.fct_sales WHERE branch_key<>assigned_branch)
           OR EXISTS (SELECT 1 FROM mart.v_net_sales WHERE branch_key<>assigned_branch)
           OR (SELECT count(*) FROM mart.fct_sales) <> (SELECT count(*) FROM mart.v_net_sales)
           OR has_table_privilege(current_user,'access_ctl.manager_branch','SELECT')
           OR has_table_privilege(current_user,'mart.fct_sales','INSERT, UPDATE, DELETE') THEN
            RAISE EXCEPTION 'Branch manager access does not match the required scope';
        END IF;
    END IF;
END $$;
