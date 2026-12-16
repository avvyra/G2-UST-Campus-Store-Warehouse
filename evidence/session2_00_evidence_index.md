# Session 2 evidence index

Verified end to end on PostgreSQL 16.15 in two fresh test databases, using the
corrected Session 1 baseline. The numbered source files and Session 1 evidence
were not edited. The dashboard is optional under the course-site update.
Reproduction commands: [Session 2 run order](../docs/08_session2_run_order.md).

| Checklist | Evidence and what it proves |
|---|---|
| 2.1 | [Watermark CDC](session2_01_watermark_cdc.md): 195 rows read, 188 inserted, 5 corrected, 1 rejected and 1 duplicate; one corrected fact keeps its key. Replay changes nothing. |
| 2.2 | [CDC and rebuild log](session2_02_cdc_and_rebuild.txt), file 03: 224 delivered rows, 4 duplicate deliveries, 210 inserts, 7 updates, and 3 deletes. LSN `48222510` is saved. `CNT-CARP-20260506-0005` line 1 is absent after the delete; the repeated update on `BKS-QPAV-20260509-0003` line 1 ends at quantity 6. |
| 2.3 | Same log, file 04: three older prices are closed at `2026-05-15 06:00:00`; new periods open at that instant. `CN-0001` facts on both sides of that point are linked to the correct product versions. Two products are new. |
| 2.4–2.5 | Same log, file 05: two late sales use the old ₱85 and ₱20 prices even though they arrived after the change. `order_channel` is present in source, staging and the fact. Legacy lines remain null. See [ADR-004](../docs/03_ADR-001_architecture.md#adr-004-store-order-channel-on-the-receipt-line). |
| 2.6 | Same log, final verification: both independently rebuilt databases produce 9,359 facts, ₱1,541,594.50 net sales, and matching fact, product-history and void-key digests. A same-database replay also matches. Three deleted keys remain absent; a deliberate stale snapshot delivery did not restore a voided key. |
| 2.7 | Same log, file 06: March 17 changes from 27 to 41 lines and ₱6,139.00 to ₱6,895.00 in gross line amounts. Zero other days change. The second backfill inserts zero lines. |
| 2.8 | See the layer map below. |
| 2.9 | [Business question outputs](session2_03_business_questions.txt): Q1–Q6, checked totals, ranks, month-over-month changes, running totals and moving averages. Each grouping level in Q1 and Q2 independently reconciles to ₱1,541,594.50. |
| 2.10 | [Governed metric evidence](session2_03_business_questions.txt): the direct net sales total and the sum of per-branch totals both return ₱1,541,594.50 from the one [governed metric view](../sql/03_marts/04_metric_net_sales.sql). |
| 2.11 | Dashboard optional; none was built. Per the course-site update, the governed-metric queries in 2.10 are sufficient. |
| 2.12 | [Q4a plans](session2_04_performance_q4.txt): the live query scans and aggregates receipt lines; the materialized-input plan scans the smaller summary. On this run both return 48 rows. Top-node shared hits fell from 340 to 8; execution time was 14.795 ms versus 0.760 ms. The aggregate inputs had zero mismatched rows. Timings are for this test run and exclude summary refresh cost. |

Q5 interpretation: In the observed in-term Monday–Saturday data, average daily
canteen net sales were **₱2,006.40** in exam weeks and **₱1,515.43** in other
weeks. Among student buyers matched to a shared college, **CCS** had the highest
net sales per buyer at **₱12,913.57**. Unmatched student buyers are excluded from
the college comparison, not assigned to a guessed college.

## 2.8 Layer map

```text
source/01…06                     src: supplied snapshots, log, and re-extract
sql/01_staging/                  stg: unchanged baseline extracts
sql/05_cdc/                      stg and temp raw batches; audit and reject ledgers
sql/02_intermediate/             int baseline and reusable typed/validated candidates
sql/03_marts/                    shared dimensions, mart dimensions/fact, governed view
sql/06_analytics/                Q1–Q6 and Q4a performance experiment
```

The same cleaner handles staged watermark rows, individual log-event payloads
and the day re-extract. In each case fact keys are resolved after cleaning,
including the Type 2 product interval that covers the sale timestamp.

## Negative tests in disposable clones

- A sale outside the date dimension stopped a watermark batch without updating
  its checkpoint (see the watermark evidence).
- A snapshot version of a deleted key was delivered with newer `updated_at`. It
  was rejected as voided, and the fact remained absent.
- Reusing an already applied LSN with a changed payload aborted the log loader;
  the fact count and saved LSN did not change. The error in the log is expected.
