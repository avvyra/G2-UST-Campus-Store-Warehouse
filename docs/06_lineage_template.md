# Campus Store lineage

The published destination is the governed metric and the Session 2 SQL reports.
A dashboard is optional and was not built for this submission.

```mermaid
flowchart LR
    A["Source 01: initial sales, products, buyers and enrollment"] --> B["src.sales and other src tables"]
    C["Source 02 / 04 / 05: table changes"] --> B
    D["Source 03: vendor log"] --> E["src.sales_change_log"]
    F["Source 06: March 17 extract"] --> G["src.sales_reextract_20260317"]
    B --> H["stg baseline and file 04 / 05 deltas"]
    E --> I["Staged LSN events"]
    G --> J["stg.stg_sales_reextract_20260317"]
    H --> K["int.int_sales, int dimensions, and typed batch candidates"]
    I --> K
    J --> K
    K --> L["rej.rejected_rows / rej.watermark_sales"]
    K --> M["shared dimensions and mart dimensions, including product price periods"]
    K --> N["mart.fct_sales at receipt-line grain"]
    M --> N
    I --> O["audit.sales_log_events and audit.sales_voids"]
    O --> N
    K --> P["audit watermarks, batch reconciliation and tests"]
    Q["access_ctl.manager_branch and campus_branch_read"] --> N
    N --> R["mart.v_net_sales, invoker rights"]
    R --> S["Q1–Q6 and direct vs branch-total metric queries"]
    R --> T["Q4 materialized summary, owner-only"]
```

| From → to | Script and what it changes |
|---|---|
| File 01 → `src` → baseline `stg` | `source/01_campus_store_source.sql` ingests the supplied extract. `sql/01_staging/01_stage_source.sql` copies values without normalizing them and records the initial sales watermark. |
| Baseline `stg` → `int` and `rej` | `sql/02_intermediate/01_clean_sales.sql` parses dates and codes, deduplicates receipt lines, and records invalid rows. `02_clean_dimensions.sql` and `03_clean_enrollment.sql` clean the reference and enrollment extracts. |
| Cleaned baseline → shared dimensions and facts | `sql/03_marts/01_load_dimensions.sql`, `03_shared_dimensions.sql`, and `02_load_fct_sales.sql` build conformed and local dimensions, then resolve the receipt-line keys. `sql/04_tests/` checks the Session 1 snapshot and records quality and freshness results. |
| Table extracts → batch candidates → updated facts | `sql/05_cdc/01_watermark_load.sql` selects sales newer than the checkpoint, stages them, reuses the cleaner, writes rejects, and advances `audit.load_watermarks` only with a reconciled batch. `03_scd2_product_price.sql` stages new product prices and closes/opens price periods before loading sales. `04_late_data_and_new_column.sql` stages `order_channel` without filling unknown legacy values. |
| `src.sales_change_log` → staged events → facts and delete ledger | `sql/05_cdc/02_change_log_load.sql` applies ordered inserts, updates and deletes once per LSN. The ledger and tombstones prevent replayed events and later snapshots from restoring voids. |
| March 17 extract → date-scoped backfill | `sql/05_cdc/05_rerun_and_backfill.sql` fills missing lines only, preserves existing/voided keys, and verifies that no other day changed. |
| Facts → governed metric → reports | `sql/03_marts/04_metric_net_sales.sql` defines the signed post-discount metric once; `sql/06_analytics/business_questions.sql` consumes it. `performance_q4.sql` creates and compares a materialized aggregate for the performance experiment. |
| Login assignment → fact access → metric | `sql/07_security/01_row_level_security.sql` limits a manager to the branch assigned to their authenticated login. The invoker-rights metric uses the caller's underlying fact policy. The all-branch materialized summary is not granted to managers. |

**Column trace:** `src.sales.line_total` (raw text) → staged `line_total`
→ parsed and checked against `quantity × unit_price − discount` in the cleaner
→ `int.int_sales.line_amount` for the initial load (typed batch amount for CDC)
→ `mart.fct_sales.line_amount` → `mart.v_net_sales.net_sales` (positive for sales,
negative for refunds) → `SUM(net_sales)` in the reports. Rejected and voided
receipt lines do not contribute.
