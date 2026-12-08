-- Session 3, item 3.1. Run after Session 2 as the warehouse owner/admin.
\set ON_ERROR_STOP on
\ir 00_branch_manager_roles.sql
BEGIN;

CREATE SCHEMA IF NOT EXISTS access_ctl;
CREATE TABLE IF NOT EXISTS access_ctl.manager_branch (
    login_role name PRIMARY KEY,
    branch_key integer NOT NULL REFERENCES mart.dim_branch(branch_key)
);
REVOKE ALL ON SCHEMA access_ctl FROM PUBLIC;
REVOKE ALL ON TABLE access_ctl.manager_branch FROM PUBLIC, campus_branch_manager,
    campus_mgr_bks_main, campus_mgr_cnt_tyk;

-- These are lab assignments, not passwords. Add another branch manager by
-- provisioning an unprivileged LOGIN, granting the group and adding one row.
DO $$
BEGIN
    IF (SELECT count(*) FROM mart.dim_branch WHERE branch_code IN ('BKS-MAIN','CNT-TYK')) <> 2 THEN
        RAISE EXCEPTION 'Load the Session 2 warehouse before provisioning branch access';
    END IF;
END $$;
INSERT INTO access_ctl.manager_branch (login_role,branch_key)
SELECT m.login_role::name,b.branch_key
FROM (VALUES ('campus_mgr_bks_main','BKS-MAIN'),('campus_mgr_cnt_tyk','CNT-TYK')) m(login_role,branch_code)
JOIN mart.dim_branch b USING (branch_code)
ON CONFLICT (login_role) DO UPDATE SET branch_key=EXCLUDED.branch_key;

-- A manager can ask for their own key, not read or edit the mapping. Use the
-- authenticated login, not an editable session variable. No row means NULL,
-- which denies access. SECURITY DEFINER needs a fixed, trusted search path.
CREATE OR REPLACE FUNCTION access_ctl.my_branch_key() RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp
AS $$
    SELECT m.branch_key FROM access_ctl.manager_branch m WHERE m.login_role = session_user;
$$;
REVOKE ALL ON FUNCTION access_ctl.my_branch_key() FROM PUBLIC;
GRANT USAGE ON SCHEMA access_ctl, mart TO campus_branch_manager;
GRANT EXECUTE ON FUNCTION access_ctl.my_branch_key() TO campus_branch_manager;

ALTER TABLE mart.fct_sales ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS campus_branch_read ON mart.fct_sales;
CREATE POLICY campus_branch_read ON mart.fct_sales FOR SELECT TO campus_branch_manager
USING (branch_key = (SELECT access_ctl.my_branch_key()));

-- Invoker rights ensure querying the governed metric does not use the view
-- owner's access. The all-branch materialized summary is not shared.
ALTER VIEW mart.v_net_sales SET (security_invoker = true);
ALTER VIEW mart.v_branch_month_term_sales SET (security_invoker = true);
REVOKE ALL ON mart.fct_sales, mart.v_net_sales, mart.dim_branch FROM PUBLIC;
GRANT SELECT ON mart.fct_sales, mart.v_net_sales, mart.dim_branch TO campus_branch_manager;
COMMIT;
