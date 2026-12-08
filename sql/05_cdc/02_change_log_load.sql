-- File 03: apply a vendor change log once per LSN, in source event order.
\set ON_ERROR_STOP on
BEGIN;
LOCK TABLE audit.load_watermarks IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE mart.fct_sales IN SHARE ROW EXCLUSIVE MODE;
\ir _sales_voids.sql

CREATE TABLE IF NOT EXISTS audit.sales_log_checkpoint (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    last_lsn bigint NOT NULL
);
INSERT INTO audit.sales_log_checkpoint (last_lsn) VALUES (0) ON CONFLICT DO NOTHING;
CREATE TABLE IF NOT EXISTS audit.sales_log_events (
    lsn bigint PRIMARY KEY, op text NOT NULL, receipt_no text NOT NULL, line_no integer NOT NULL,
    committed_at timestamp NOT NULL, raw_event jsonb NOT NULL
);
CREATE TABLE IF NOT EXISTS audit.sales_log_batches (
    batch_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    lsn_before bigint NOT NULL, lsn_after bigint NOT NULL,
    rows_read bigint NOT NULL, duplicate_deliveries bigint NOT NULL,
    inserted bigint NOT NULL, updated bigint NOT NULL, deleted bigint NOT NULL,
    facts_before bigint NOT NULL, facts_after bigint NOT NULL,
    pesos_before numeric NOT NULL, pesos_after numeric NOT NULL, delta_pesos numeric NOT NULL,
    CHECK (lsn_after >= lsn_before),
    CHECK (rows_read = duplicate_deliveries + inserted + updated + deleted),
    CHECK (facts_after = facts_before + inserted - deleted),
    CHECK (pesos_after = pesos_before + delta_pesos)
);

-- Validate the log before casting. A malformed event or reused LSN aborts the
-- complete batch; the feed does not permit advancing past an unapplied event.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM audit.load_watermarks WHERE load_name = 'session2_sales_watermark' AND watermark_at >= '2026-05-07') THEN
        RAISE EXCEPTION 'Run the file 02 checkpoint before applying file 03';
    END IF;
    IF EXISTS (SELECT 1 FROM src.sales_change_log WHERE
        lsn IS NULL OR btrim(lsn) !~ '^[0-9]+$' OR NOT pg_input_is_valid(btrim(lsn), 'bigint')
        OR op IS NULL OR upper(btrim(op)) NOT IN ('I', 'U', 'D')
        OR committed_at IS NULL OR btrim(committed_at) !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$'
        OR NOT pg_input_is_valid(btrim(committed_at), 'timestamp without time zone')
        OR nullif(btrim(receipt_no), '') IS NULL
        OR line_no IS NULL OR btrim(line_no) !~ '^[0-9]+$' OR NOT pg_input_is_valid(btrim(line_no), 'integer')
        OR btrim(line_no) ~ '^0+$') THEN
        RAISE EXCEPTION 'Invalid change-log event identity; checkpoint unchanged';
    END IF;
END $$;

CREATE TEMP TABLE cdc_log_raw ON COMMIT DROP AS
SELECT btrim(s.lsn)::bigint AS event_lsn, upper(btrim(s.op)) AS event_op,
       btrim(s.committed_at)::timestamp AS event_time, to_jsonb(s) AS event_payload,
       upper(btrim(s.receipt_no)) AS event_receipt, btrim(s.line_no)::integer AS event_line,
       s.receipt_no, s.line_no, s.sold_at, s.branch_code, s.product_code, s.customer_id,
       s.txn_type, s.quantity, s.unit_price, s.discount, s.line_total, s.payment_method, s.committed_at AS updated_at
FROM src.sales_change_log s;
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM cdc_log_raw GROUP BY event_lsn HAVING count(DISTINCT event_payload) > 1)
       OR EXISTS (SELECT 1 FROM cdc_log_raw r JOIN audit.sales_log_events e ON e.lsn = r.event_lsn WHERE e.raw_event <> r.event_payload)
       OR EXISTS (SELECT 1 FROM cdc_log_raw r CROSS JOIN audit.sales_log_checkpoint c
                  WHERE r.event_lsn <= c.last_lsn AND NOT EXISTS (SELECT 1 FROM audit.sales_log_events e WHERE e.lsn = r.event_lsn)) THEN
        RAISE EXCEPTION 'Conflicting or previously unapplied LSN at/below checkpoint';
    END IF;
END $$;

CREATE TEMP TABLE log_events ON COMMIT DROP AS
SELECT DISTINCT ON (event_lsn) r.* FROM cdc_log_raw r CROSS JOIN audit.sales_log_checkpoint c
WHERE r.event_lsn > c.last_lsn ORDER BY r.event_lsn;
CREATE TEMP TABLE log_sales_input ON COMMIT DROP AS SELECT * FROM log_events WHERE event_op IN ('I', 'U');
\set sales_batch_input pg_temp.log_sales_input
\set sales_event_partition event_lsn
\ir ../02_intermediate/01_clean_sales.sql
\unset sales_batch_input
\unset sales_event_partition

DO $$
DECLARE
    e record;
    c record;
    previous_amount numeric;
    old_count bigint;
    old_pesos numeric;
    old_lsn bigint;
    changes_i bigint := 0;
    changes_u bigint := 0;
    changes_d bigint := 0;
    peso_change numeric := 0;
    event_count bigint;
    inbound_count bigint;
    chosen_product integer;
    product_matches bigint;
    chosen_date integer;
    chosen_term integer;
    chosen_branch integer;
    chosen_customer integer;
BEGIN
    SELECT last_lsn INTO old_lsn FROM audit.sales_log_checkpoint;
    SELECT count(*), coalesce(sum(line_amount), 0) INTO old_count, old_pesos FROM mart.fct_sales;
    SELECT count(*) INTO event_count FROM log_events;
    SELECT count(*) INTO inbound_count FROM cdc_log_raw WHERE event_lsn > old_lsn;
    FOR e IN SELECT * FROM log_events ORDER BY event_lsn LOOP
        SELECT line_amount INTO previous_amount FROM mart.fct_sales
        WHERE receipt_no = e.event_receipt AND line_no = e.event_line;
        IF (e.event_op = 'I' AND previous_amount IS NOT NULL)
           OR (e.event_op IN ('U', 'D') AND previous_amount IS NULL) THEN
            RAISE EXCEPTION 'Unexpected target existence for operation % at LSN %', e.event_op, e.event_lsn;
        END IF;
        IF e.event_op = 'D' THEN
            DELETE FROM mart.fct_sales WHERE receipt_no = e.event_receipt AND line_no = e.event_line;
            INSERT INTO audit.sales_voids VALUES (e.event_receipt, e.event_line, e.event_lsn, e.event_time)
            ON CONFLICT (receipt_no, line_no) DO UPDATE SET void_lsn = EXCLUDED.void_lsn, voided_at = EXCLUDED.voided_at;
            changes_d := changes_d + 1;
            peso_change := peso_change - previous_amount;
        ELSE
            SELECT * INTO c FROM session1_sales_candidates WHERE event_lsn = e.event_lsn;
            IF NOT FOUND OR c.reject_reason <> '' THEN
                RAISE EXCEPTION 'Invalid change log at LSN %: %', e.event_lsn, c.reject_reason;
            END IF;
            SELECT date_key, term_key INTO chosen_date, chosen_term FROM shared.dim_date WHERE full_date = c.clean_sold_at::date;
            SELECT branch_key INTO chosen_branch FROM mart.dim_branch WHERE branch_code = c.clean_branch;
            SELECT customer_key INTO chosen_customer FROM mart.dim_customer WHERE customer_id = c.clean_customer;
            SELECT count(*), min(product_key) INTO product_matches, chosen_product
            FROM mart.dim_product WHERE product_code = c.clean_product
              AND c.clean_sold_at >= valid_from AND c.clean_sold_at < valid_to;
            IF chosen_date IS NULL OR chosen_branch IS NULL OR product_matches <> 1 THEN
                RAISE EXCEPTION 'Fact key lookup failed at LSN %', e.event_lsn;
            END IF;
            INSERT INTO mart.fct_sales (receipt_no,line_no,sold_at,date_key,term_key,branch_key,product_key,customer_key,
                txn_type,payment_method,quantity,unit_price,discount_amount,line_amount,source_updated_at)
            VALUES (c.clean_receipt,c.clean_line,c.clean_sold_at,chosen_date,chosen_term,chosen_branch,chosen_product,
                coalesce(chosen_customer,-1),c.clean_txn,c.clean_payment,c.clean_quantity,c.clean_unit_price,
                c.clean_discount,c.clean_line_total,c.clean_updated_at)
            ON CONFLICT (receipt_no,line_no) DO UPDATE SET
                sold_at=EXCLUDED.sold_at,date_key=EXCLUDED.date_key,term_key=EXCLUDED.term_key,branch_key=EXCLUDED.branch_key,
                product_key=EXCLUDED.product_key,customer_key=EXCLUDED.customer_key,txn_type=EXCLUDED.txn_type,
                payment_method=EXCLUDED.payment_method,quantity=EXCLUDED.quantity,unit_price=EXCLUDED.unit_price,
                discount_amount=EXCLUDED.discount_amount,line_amount=EXCLUDED.line_amount,source_updated_at=EXCLUDED.source_updated_at;
            IF e.event_op = 'I' THEN
                DELETE FROM audit.sales_voids WHERE receipt_no = e.event_receipt AND line_no = e.event_line;
                changes_i := changes_i + 1;
            ELSE
                changes_u := changes_u + 1;
            END IF;
            peso_change := peso_change + c.clean_line_total::numeric(12,2) - coalesce(previous_amount, 0);
        END IF;
        INSERT INTO audit.sales_log_events VALUES (e.event_lsn, e.event_op, e.event_receipt, e.event_line, e.event_time, e.event_payload);
    END LOOP;
    UPDATE audit.sales_log_checkpoint SET last_lsn = (SELECT max(event_lsn) FROM log_events) WHERE event_count > 0;
    INSERT INTO audit.sales_log_batches (lsn_before,lsn_after,rows_read,duplicate_deliveries,inserted,updated,deleted,
        facts_before,facts_after,pesos_before,pesos_after,delta_pesos)
    SELECT old_lsn, (SELECT last_lsn FROM audit.sales_log_checkpoint), inbound_count, inbound_count-event_count,
           changes_i,changes_u,changes_d,old_count,count(*),old_pesos,coalesce(sum(line_amount),0),peso_change
    FROM mart.fct_sales;
END $$;
SELECT currval(pg_get_serial_sequence('audit.sales_log_batches','batch_id')) AS log_batch_id \gset
COMMIT;
SELECT * FROM audit.sales_log_batches WHERE batch_id = :log_batch_id;
\unset log_batch_id
