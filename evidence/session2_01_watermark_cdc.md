# Session 2 evidence 2.1 — Watermark CDC (source file 02)

Verified on PostgreSQL 16.15 from the corrected Session 1 baseline. This run
uses only source files 01 and 02. The complete SQL and capture queries are in
`sql/05_cdc/run_file02_demo.sql`.

```powershell
createdb -h 127.0.0.1 -p 55432 -U postgres campus_store_s2
psql -X -h 127.0.0.1 -p 55432 -U postgres -d campus_store_s2 -v ON_ERROR_STOP=1 -f .\sql\05_cdc\run_file02_demo.sql
```

## Initial checkpoint and corrected line

PostgreSQL output before file 02:

```text
       load_name       |    watermark_at
-----------------------+---------------------
 session1_initial_load | 2026-04-30 16:58:03

 sales_key |      receipt_no       | line_no | quantity | line_amount |  source_updated_at
-----------+-----------------------+---------+----------+-------------+---------------------
      8730 | CNT-TYK-20260427-0006 |       1 |        1 |       85.00 | 2026-04-27 07:54:35
```

PostgreSQL output after file 02 and the CDC loader:

```text
 sales_key |      receipt_no       | line_no | quantity | line_amount |  source_updated_at
-----------+-----------------------+---------+----------+-------------+---------------------
      8730 | CNT-TYK-20260427-0006 |       1 |        2 |      170.00 | 2026-05-04 09:10:05

 batch_id |       receipt_no       | line_no |                                    reason
----------+------------------------+---------+------------------------------------------------------------------------------
        1 | CNT-CARP-20260507-0004 | 2       | quantity is invalid; line_total does not match quantity, price, and discount
```

The correction kept the same surrogate key and changed the quantity and amount.
The invalid line was retained in the reject table instead of being inserted.

## Batch audit and loader rerun

Selected columns from the two `audit.watermark_sales_batches` rows:

| Run | Watermark before | Watermark after | Read | Inserted | Updated | Rejected | Exact duplicates | Older versions |
|---|---|---|---:|---:|---:|---:|---:|---:|
| First | 2026-04-30 16:58:03 | 2026-05-07 17:55:31 | 195 | 188 | 5 | 1 | 1 | 0 |
| Rerun | 2026-05-07 17:55:31 | 2026-05-07 17:55:31 | 0 | 0 | 0 | 0 | 0 | 0 |

| Run | Facts before | Facts after | Gross line amounts before | Net sales before | Inserted gross line amounts | Correction delta | Gross line amounts after | Net sales after |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| First | 8,780 | 8,968 | 1,496,659.80 | 1,467,081.20 | 27,186.30 | 210.00 | 1,524,056.10 | 1,494,477.50 |
| Rerun | 8,968 | 8,968 | 1,524,056.10 | 1,494,477.50 | 0.00 | 0.00 | 1,524,056.10 | 1,494,477.50 |

Gross amounts are shown separately from net sales, which applies the governed
SALE-minus-REFUND definition. The checkpoint advanced after the first run; a
second run of the **loader only** made no fact or watermark changes. The
net figures are from an independent source-CSV replay that matches the
audited fact counts and gross amounts. The reconciliation query returned:

```text
 batch_id | unexplained_source_rows | unexplained_fact_rows | unexplained_pesos
----------+-------------------------+-----------------------+-------------------
        1 |                       0 |                     0 |              0.00
        2 |                       0 |                     0 |              0.00
```

## Failure test (disposable clone only)

I cloned the post-rerun database and inserted a newer candidate whose `sold_at`
was outside the date dimension. I did not change the source file or baseline.

```sql
INSERT INTO src.sales
SELECT receipt_no, line_no, '2027-01-01 12:00:00', branch_code, product_code,
       customer_id, txn_type, quantity, unit_price, discount, line_total,
       payment_method, '2026-05-08 00:00:00'
FROM src.sales
WHERE receipt_no = 'CNT-TYK-20260427-0006' AND line_no = '1';
```

Running `sql/05_cdc/01_watermark_load.sql` on that clone reported:

```text
ERROR:  CDC date, branch or as-of product lookup failed; facts and watermark unchanged
```

A separate connection confirmed the persisted watermark was
`2026-05-07 17:55:31`, the fact table still had `8968` rows, and no third
successful audit batch was recorded.
