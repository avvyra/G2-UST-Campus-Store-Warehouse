-- File 04: close and open product price versions before loading new sales.
\set ON_ERROR_STOP on
BEGIN;
LOCK TABLE audit.load_watermarks IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE mart.dim_product IN SHARE ROW EXCLUSIVE MODE;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM audit.sales_log_checkpoint WHERE last_lsn > 0) THEN
        RAISE EXCEPTION 'Apply and verify file 03 before file 04';
    END IF;
END $$;

CREATE TABLE IF NOT EXISTS stg.stg_product_cdc (LIKE stg.stg_products);
TRUNCATE stg.stg_product_cdc;
INSERT INTO stg.stg_product_cdc (product_code,product_name,category,unit_price,is_active,updated_at)
SELECT product_code,product_name,category,unit_price,is_active,updated_at FROM src.products;

CREATE TEMP TABLE new_product_prices ON COMMIT DROP AS
WITH parsed AS (
    SELECT upper(nullif(btrim(product_code),'')) AS product_code, nullif(btrim(product_name),'') AS product_name,
           coalesce(nullif(btrim(category),''),'Uncategorized') AS category,
           CASE WHEN pg_input_is_valid(replace(replace(replace(upper(btrim(unit_price)),'PHP',''),',',''),' ',''),'numeric')
                THEN replace(replace(replace(upper(btrim(unit_price)),'PHP',''),',',''),' ','')::numeric END AS unit_price,
           CASE WHEN upper(btrim(is_active)) IN ('Y','YES','TRUE','1') THEN true
                WHEN upper(btrim(is_active)) IN ('N','NO','FALSE','0') THEN false END AS is_active,
           CASE WHEN pg_input_is_valid(btrim(updated_at),'timestamp without time zone') THEN btrim(updated_at)::timestamp END AS effective_at
    FROM stg.stg_product_cdc
    WHERE btrim(updated_at) >= '2026-05-15' -- the numbered source file identifies this change window
)
SELECT p.*, d.product_key AS old_key, d.unit_price AS old_price, d.valid_from AS old_valid_from
FROM parsed p LEFT JOIN mart.dim_product d ON d.product_code = p.product_code AND d.is_current;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM new_product_prices) THEN
        RAISE EXCEPTION 'Apply source file 04 before running this loader';
    END IF;
    IF EXISTS (SELECT 1 FROM new_product_prices WHERE product_code IS NULL OR product_name IS NULL
               OR unit_price IS NULL OR NOT (unit_price > 0 AND unit_price < 100000000)
               OR is_active IS NULL OR effective_at IS NULL
               OR (old_key IS NOT NULL AND effective_at < old_valid_from)
               OR (old_key IS NOT NULL AND unit_price <> old_price AND effective_at <= old_valid_from))
       OR EXISTS (SELECT 1 FROM new_product_prices GROUP BY product_code HAVING count(*) > 1) THEN
        RAISE EXCEPTION 'Invalid, non-increasing, or ambiguous product version';
    END IF;
END $$;

-- Half-open intervals: sale at effective_at belongs to the new version.
UPDATE mart.dim_product d SET valid_to = p.effective_at, is_current = false
FROM new_product_prices p WHERE d.product_key = p.old_key AND p.old_price <> p.unit_price;

INSERT INTO mart.dim_product (product_code,product_name,category,unit_price,valid_from)
SELECT product_code,product_name,category,unit_price,effective_at
FROM new_product_prices WHERE old_key IS NULL OR old_price <> unit_price
ORDER BY product_code;

-- Name/category are Type 1; preserve historical prices and effective ranges.
UPDATE mart.dim_product d SET product_name = p.product_name, category = p.category
FROM new_product_prices p WHERE d.product_code = p.product_code
AND (d.product_name,d.category) IS DISTINCT FROM (p.product_name,p.category);

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM mart.dim_product WHERE valid_from >= valid_to)
       OR EXISTS (SELECT 1 FROM mart.dim_product GROUP BY product_code HAVING count(*) FILTER (WHERE is_current) <> 1)
       OR EXISTS (SELECT 1 FROM mart.dim_product a JOIN mart.dim_product b ON a.product_code=b.product_code
                  AND a.product_key < b.product_key AND a.valid_from < b.valid_to AND b.valid_from < a.valid_to) THEN
        RAISE EXCEPTION 'Broken SCD2 product intervals';
    END IF;
END $$;
SELECT product_code, old_price, unit_price AS incoming_price, effective_at,
       CASE WHEN old_key IS NULL THEN 'new' WHEN old_price <> unit_price THEN 'price version' ELSE 'no new version' END AS action
FROM new_product_prices ORDER BY product_code;
COMMIT;

-- Dimension load is committed first. If this fact transaction fails, rerun
-- this script; matching active prices do not create duplicate versions.
\ir 01_watermark_load.sql
