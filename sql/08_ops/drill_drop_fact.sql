-- DESTRUCTIVE. Run only on a disposable drill database AFTER a verified dump.
-- Pass -v confirm_drill=YES as an explicit acknowledgment.
\set ON_ERROR_STOP on
\if :{?confirm_drill}
    SELECT :'confirm_drill' = 'YES' AND current_database() ~ '^campus_s3_drill_[a-z0-9_]+$' AS allow_drop \gset
    \if :allow_drop
        DROP TABLE mart.fct_sales CASCADE;
        SELECT to_regclass('mart.fct_sales') IS NULL AS fact_missing,
               to_regclass('mart.v_net_sales') IS NULL AS metric_missing,
               to_regclass('mart.v_branch_month_term_sales') IS NULL AS aggregate_view_missing,
               to_regclass('mart.mv_branch_month_term_sales') IS NULL AS summary_missing,
               NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='mart' AND tablename='fct_sales') AS policy_missing;
    \else
        DO $$ BEGIN RAISE EXCEPTION 'Refusing DROP: require confirm_drill=YES and a campus_s3_drill_* database'; END $$;
    \endif
\else
    DO $$ BEGIN RAISE EXCEPTION 'Refusing DROP without confirm_drill=YES'; END $$;
\endif
