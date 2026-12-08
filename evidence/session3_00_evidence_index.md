# Session 3 evidence: governance and recovery

Tested on PostgreSQL **16.15** from merged Session 2 (`d679e4c`) and the Session 3
working tree. The recovery exercise used disposable databases; it did not
modify the Session 1 or Session 2 baselines. The live demo (3.5) is not included.

| Item | Evidence and result |
|---|---|
| **3.1 Branch RLS** | [Policy and separate login tests](session3_01_branch_security.txt). The owner sees **9,359** facts. `campus_mgr_bks_main` sees **1,915** lines from BKS-MAIN only; `campus_mgr_cnt_tyk` sees **2,835** from CNT-TYK only. The same restriction applies to `mart.v_net_sales`. Direct access to the private mapping and all-branch summary, and assuming the other manager's identity, were denied. |
| **3.2 Lineage** | [Lineage diagram and column trace](../docs/06_lineage_template.md). Shows initial and CDC sources, staging, cleaning, history, deletes, rejection/audit points, and the path from `line_total` to the governed metric and SQL reports. The optional dashboard was not built. |
| **3.3 Recovery** | [Backup, damage and restore transcript](session3_02_recovery.txt). The custom archive was **848,128 bytes**; dump **1.160 s** and same-cluster restore **1.394 s**, not including target database creation. The drill dropped the fact and dependent views. The restored database matches **9,359** facts and **₱1,541,594.50** net sales, with identical fingerprints and manager access. |
| **3.4 Runbook** | [One-page runbook](../docs/07_runbook_template.md). Covers first load, later batches, replay/backfill, backup, restore, and who to contact when checks fail. The fresh build measured **5.894 s** after database creation. |

## Restore findings

- The archive recovered the fact, governed metric, aggregate view, populated
  summary, row-level policy, mapping, and grants. No manual repair was required
  on the **same cluster**.
- A second restore on a fresh, isolated cluster verified the prerequisite that
  single-database dumps do not include cluster-level roles. Bootstrapping the
  roles first, then restoring the archive, preserved the owner fingerprint and
  branch-manager restriction. No passwords or archive files are in Git.
- The permission errors and the unconfirmed-DROP error in the transcripts are
  intentional negative tests, not failed recovery steps.

Reproduction: [README security commands](../README.md#session-3-governance-and-recovery-30-points)
and [backup and restore commands](../sql/08_ops/backup_and_restore.md).
