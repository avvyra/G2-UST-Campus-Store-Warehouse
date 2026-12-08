-- SESSION 1, task 4: Audit totals
/* This query compares the raw staged sales with cleaned sales and the warehouse fact.
row counts are accounted for as:
loaded rows + rejected winning rows + exact duplicate rows removed
+ older conflicting copies removed.
Peso totals use parsed source line_total values. Duplicate and rejected amounts
are shown separately so the difference from the loaded warehouse amount is visible.
Run this query after each load. A successful reconciliation should show:
row_reconciliation_pass = true
cleaned_keys_missing_from_fact = 0
fact_keys_absent_from_cleaned = 0
source_peso_difference_unexplained = 0
loaded_source_vs_intermediate_difference = 0
intermediate_vs_fact_difference = 0
unaccounted_winning_rows = 0
if a source line_total cannot be parsed, it is counted separately and
money_reconciliation_pass will be false until that amount is explained.
*/ 
WITH source_rows AS (
    SELECT
        s.*,
        upper(btrim(s.receipt_no)) AS audit_receipt_no,
        CASE
            WHEN pg_input_is_valid(btrim(s.line_no), 'integer')
            THEN btrim(s.line_no)::integer
            ELSE NULL
        END AS audit_line_integer,
        CASE
            WHEN pg_input_is_valid(
                btrim(s.updated_at),
                'timestamp without time zone'
            )
            THEN btrim(s.updated_at)::timestamp
            ELSE NULL
        END AS audit_updated_at,
        replace(
            replace(
                replace(upper(btrim(s.line_total)), 'PHP', ''),
                ',',
                ''
            ),
            ' ',
            ''
        ) AS audit_line_total_token,
        to_jsonb(s) AS audit_raw_row,
        to_jsonb(s)::text AS audit_raw_sort_key
    FROM stg.stg_sales s
),
parsed_source AS (
    SELECT
        source_rows.*,
        CASE
            WHEN pg_input_is_valid(audit_line_total_token, 'numeric')
            THEN audit_line_total_token::numeric
            ELSE NULL
        END AS audit_line_total
    FROM source_rows
),
exact_ranked AS (
    SELECT
        parsed_source.*,
        row_number() OVER (
            PARTITION BY audit_raw_row
            ORDER BY audit_raw_sort_key
        ) AS exact_copy_number
    FROM parsed_source
),
version_ranked AS (
    SELECT
        exact_ranked.*,
        row_number() OVER (
            PARTITION BY
                CASE
                    WHEN audit_receipt_no IS NOT NULL
                     AND audit_receipt_no <> ''
                     AND audit_line_integer >= 1
                    THEN audit_receipt_no
                END,
                CASE
                    WHEN audit_receipt_no IS NOT NULL
                     AND audit_receipt_no <> ''
                     AND audit_line_integer >= 1
                    THEN audit_line_integer
                END,
                CASE
                    WHEN audit_receipt_no IS NULL
                      OR audit_receipt_no = ''
                      OR audit_line_integer IS NULL
                      OR audit_line_integer < 1
                    THEN audit_raw_sort_key
                END
            ORDER BY
                audit_updated_at DESC NULLS LAST,
                audit_raw_sort_key DESC
        ) AS version_number
    FROM exact_ranked
    WHERE exact_copy_number = 1
),
exact_duplicate_totals AS (
    SELECT
        count(*) FILTER (
            WHERE exact_copy_number > 1
        ) AS exact_duplicate_rows,
        coalesce(
            sum(audit_line_total) FILTER (
                WHERE exact_copy_number > 1
            ),
            0
        ) AS exact_duplicate_pesos
    FROM exact_ranked
),
conflicting_copy_totals AS (
    SELECT
        count(*) FILTER (
            WHERE version_number > 1
        ) AS conflicting_copy_rows,
        coalesce(
            sum(audit_line_total) FILTER (
                WHERE version_number > 1
            ),
            0
        ) AS conflicting_copy_pesos
    FROM version_ranked
),
duplicate_totals AS (
    SELECT
        e.exact_duplicate_rows,
        e.exact_duplicate_pesos,
        c.conflicting_copy_rows,
        c.conflicting_copy_pesos
    FROM exact_duplicate_totals e
    CROSS JOIN conflicting_copy_totals c
),
winner_rows AS (
    SELECT
        v.*,
        CASE
            WHEN i.receipt_no IS NOT NULL THEN 'loaded'
            WHEN r.reject_key IS NOT NULL THEN 'rejected'
            ELSE 'unaccounted'
        END AS row_disposition
    FROM version_ranked v
    LEFT JOIN int.int_sales i
        ON i.receipt_no = v.audit_receipt_no
       AND i.line_no = v.audit_line_integer
    LEFT JOIN rej.rejected_rows r
        ON r.source_table = 'src.sales'
       AND r.raw_row = v.audit_raw_row
    WHERE v.version_number = 1
),
source_totals AS (
    SELECT
        count(*) AS source_rows,
        count(*) FILTER (
            WHERE audit_line_total IS NULL
        ) AS unparseable_line_total_rows,
        coalesce(sum(audit_line_total), 0) AS source_pesos
    FROM parsed_source
),
winner_totals AS (
    SELECT
        count(*) FILTER (
            WHERE row_disposition = 'loaded'
        ) AS loaded_winner_rows,
        count(*) FILTER (
            WHERE row_disposition = 'rejected'
        ) AS rejected_winner_rows,
        count(*) FILTER (
            WHERE row_disposition = 'unaccounted'
        ) AS unaccounted_winning_rows,
        coalesce(
            sum(audit_line_total) FILTER (
                WHERE row_disposition = 'loaded'
            ),
            0
        ) AS loaded_source_winner_pesos,
        coalesce(
            sum(audit_line_total) FILTER (
                WHERE row_disposition = 'rejected'
            ),
            0
        ) AS rejected_winner_pesos
    FROM winner_rows
),
reject_totals AS (
    SELECT count(*) AS rejected_rows
    FROM rej.rejected_rows
    WHERE source_table = 'src.sales'
),
warehouse_totals AS (
    SELECT
        count(*) AS intermediate_rows,
        coalesce(sum(line_amount), 0) AS intermediate_pesos
    FROM int.int_sales
),
fact_totals AS (
    SELECT
        count(*) AS fact_rows,
        coalesce(sum(line_amount), 0) AS fact_pesos
    FROM mart.fct_sales
),
key_reconciliation AS (
    SELECT
        (
            SELECT count(*)
            FROM int.int_sales s
            WHERE NOT EXISTS (
                SELECT 1
                FROM mart.fct_sales f
                WHERE f.receipt_no = s.receipt_no
                  AND f.line_no = s.line_no
            )
        ) AS cleaned_keys_missing_from_fact,
        (
            SELECT count(*)
            FROM mart.fct_sales f
            WHERE NOT EXISTS (
                SELECT 1
                FROM int.int_sales s
                WHERE s.receipt_no = f.receipt_no
                  AND s.line_no = f.line_no
            )
        ) AS fact_keys_absent_from_cleaned
)
SELECT
    s.source_rows,
    w.intermediate_rows AS loaded_intermediate_rows,
    f.fact_rows,
    r.rejected_rows,
    d.exact_duplicate_rows,
    d.conflicting_copy_rows,
    (
        s.source_rows =
            w.intermediate_rows
            + r.rejected_rows
            + d.exact_duplicate_rows
            + d.conflicting_copy_rows
        AND wt.loaded_winner_rows = w.intermediate_rows
        AND wt.rejected_winner_rows = r.rejected_rows
        AND wt.unaccounted_winning_rows = 0
        AND f.fact_rows = w.intermediate_rows
        AND k.cleaned_keys_missing_from_fact = 0
        AND k.fact_keys_absent_from_cleaned = 0
    ) AS row_reconciliation_pass,
    k.cleaned_keys_missing_from_fact,
    k.fact_keys_absent_from_cleaned,

    s.source_pesos,
    d.exact_duplicate_pesos,
    d.conflicting_copy_pesos,
    wt.rejected_winner_pesos,
    wt.loaded_source_winner_pesos,
    s.source_pesos
        - d.exact_duplicate_pesos
        - d.conflicting_copy_pesos
        - wt.rejected_winner_pesos
        - wt.loaded_source_winner_pesos
        AS source_peso_difference_unexplained,

    wt.loaded_source_winner_pesos - w.intermediate_pesos
        AS loaded_source_vs_intermediate_difference,
    w.intermediate_pesos - f.fact_pesos
        AS intermediate_vs_fact_difference,

    wt.unaccounted_winning_rows,
    s.unparseable_line_total_rows,
    (
        s.unparseable_line_total_rows = 0
        AND s.source_pesos
            - d.exact_duplicate_pesos
            - d.conflicting_copy_pesos
            - wt.rejected_winner_pesos
            - wt.loaded_source_winner_pesos = 0
        AND wt.loaded_source_winner_pesos - w.intermediate_pesos = 0
        AND w.intermediate_pesos - f.fact_pesos = 0
        AND wt.unaccounted_winning_rows = 0
    ) AS money_reconciliation_pass
FROM source_totals s
CROSS JOIN duplicate_totals d
CROSS JOIN winner_totals wt
CROSS JOIN reject_totals r
CROSS JOIN warehouse_totals w
CROSS JOIN fact_totals f
CROSS JOIN key_reconciliation k;

-- This reconciliation accounts for every source sale row and peso. It also
-- checks fact row counts and both directions of receipt-line key coverage.
-- The warehouse total is expected to differ from the raw source total by
-- rejected rows and removed duplicates; the differences should be explained.
