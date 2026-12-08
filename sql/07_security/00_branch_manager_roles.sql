-- Cluster-wide roles. Run as a PostgreSQL administrator before provisioning
-- access, or before restoring ACLs on a new cluster. No passwords are stored.
\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE
    login_name text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='campus_branch_manager') THEN
        CREATE ROLE campus_branch_manager NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='campus_branch_manager'
               AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
        RAISE EXCEPTION 'campus_branch_manager exists with unexpected privileges; inspect before proceeding';
    END IF;
    FOREACH login_name IN ARRAY ARRAY['campus_mgr_bks_main','campus_mgr_cnt_tyk'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname=login_name) THEN
            EXECUTE format('CREATE ROLE %I LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',login_name);
        END IF;
        IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname=login_name
                   AND (NOT rolcanlogin OR NOT rolinherit OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
            RAISE EXCEPTION '% exists with unexpected role attributes; inspect before proceeding',login_name;
        END IF;
        EXECUTE format('GRANT campus_branch_manager TO %I',login_name);
    END LOOP;

    -- Do not silently reuse privileged accounts or let one manager assume the
    -- other login. On a conflict, stop so an administrator can inspect it.
    IF EXISTS (
        SELECT 1 FROM pg_auth_members m JOIN pg_roles child ON child.oid=m.member
        JOIN pg_roles parent ON parent.oid=m.roleid
        WHERE child.rolname IN ('campus_branch_manager','campus_mgr_bks_main','campus_mgr_cnt_tyk')
          AND NOT (child.rolname IN ('campus_mgr_bks_main','campus_mgr_cnt_tyk')
                   AND parent.rolname='campus_branch_manager' AND NOT m.admin_option)
    ) THEN
        RAISE EXCEPTION 'Unexpected branch-manager role membership; inspect before proceeding';
    END IF;
END $$;
COMMIT;
