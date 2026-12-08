-- Run as the warehouse owner after applying branch security. This report
-- records the grants as well as the effective capabilities of the group.
\set ON_ERROR_STOP on
\pset pager off
\echo === Branch-manager group: direct table/view grants ===
SELECT table_schema,table_name,grantee,privilege_type,is_grantable
FROM information_schema.role_table_grants
WHERE grantee='campus_branch_manager' AND table_schema IN ('mart','access_ctl')
ORDER BY table_schema,table_name,privilege_type;

\echo === Branch-manager group: effective object access (owner probe) ===
WITH objects(object_name) AS (
    VALUES ('mart.fct_sales'),('mart.v_net_sales'),('mart.dim_branch'),
           ('access_ctl.manager_branch'),('mart.v_branch_month_term_sales'),('mart.mv_branch_month_term_sales')
)
SELECT object_name,to_regclass(object_name) IS NOT NULL AS object_exists,
       coalesce(has_table_privilege('campus_branch_manager',to_regclass(object_name),'SELECT'),false) AS can_select,
       coalesce(has_table_privilege('campus_branch_manager',to_regclass(object_name),'INSERT, UPDATE, DELETE, TRUNCATE'),false) AS can_write
FROM objects ORDER BY object_name;
SELECT has_schema_privilege('campus_branch_manager','mart','USAGE') AS mart_usage,
       has_schema_privilege('campus_branch_manager','access_ctl','USAGE') AS access_schema_usage,
       has_function_privilege('campus_branch_manager','access_ctl.my_branch_key()','EXECUTE') AS own_branch_lookup,
       has_schema_privilege('campus_branch_manager','access_ctl','CREATE') AS can_create_in_access_schema;
