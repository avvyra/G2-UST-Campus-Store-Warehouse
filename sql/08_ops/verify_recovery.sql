-- Owner-only verification. Run before backup and after restoration into the
-- new database, then repeat the actual manager connections separately.
\set ON_ERROR_STOP on
\pset pager off
\ir ../05_cdc/verify_session2.sql

SELECT schemaname,tablename,policyname,roles,cmd,qual
FROM pg_policies WHERE schemaname='mart' AND tablename='fct_sales';
SELECT c.relname,c.relrowsecurity,c.reloptions
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='mart' AND c.relname IN ('fct_sales','v_net_sales','v_branch_month_term_sales') ORDER BY c.relname;
SELECT count(*) AS manager_assignments FROM access_ctl.manager_branch;
SELECT count(*) AS summary_rows FROM mart.mv_branch_month_term_sales;
\ir ../07_security/03_verify_grants.sql

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid='mart.fct_sales'::regclass AND relrowsecurity)
       OR NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='mart' AND tablename='fct_sales'
                      AND policyname='campus_branch_read' AND cmd='SELECT' AND roles=ARRAY['campus_branch_manager']::name[])
       OR NOT EXISTS (SELECT 1 FROM pg_class WHERE oid='mart.v_net_sales'::regclass AND 'security_invoker=true'=ANY(reloptions))
       OR (SELECT count(*) FROM access_ctl.manager_branch WHERE login_role IN ('campus_mgr_bks_main','campus_mgr_cnt_tyk')) <> 2
       OR NOT has_table_privilege('campus_branch_manager','mart.v_net_sales','SELECT')
       OR NOT has_table_privilege('campus_branch_manager','mart.fct_sales','SELECT')
       OR has_schema_privilege('campus_branch_manager','access_ctl','CREATE')
       OR NOT has_function_privilege('campus_branch_manager','access_ctl.my_branch_key()','EXECUTE')
       OR has_table_privilege('campus_branch_manager','mart.fct_sales','INSERT, UPDATE, DELETE, TRUNCATE')
       OR has_table_privilege('campus_branch_manager','access_ctl.manager_branch','SELECT, INSERT, UPDATE, DELETE, TRUNCATE')
       OR has_table_privilege('campus_branch_manager','mart.v_branch_month_term_sales','SELECT')
       OR has_table_privilege('campus_branch_manager','mart.mv_branch_month_term_sales','SELECT') THEN
        RAISE EXCEPTION 'RLS, policy, view options, account mappings, or grants are missing or incorrect';
    END IF;
    IF EXISTS ((SELECT * FROM mart.v_branch_month_term_sales EXCEPT ALL SELECT * FROM mart.mv_branch_month_term_sales)
              UNION ALL
              (SELECT * FROM mart.mv_branch_month_term_sales EXCEPT ALL SELECT * FROM mart.v_branch_month_term_sales)) THEN
        RAISE EXCEPTION 'The materialized summary does not match live facts';
    END IF;
END $$;
