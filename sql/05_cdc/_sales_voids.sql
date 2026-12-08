-- Receipt-line tombstones survive subsequent snapshots and day re-extracts.
CREATE TABLE IF NOT EXISTS audit.sales_voids (
    receipt_no text NOT NULL,
    line_no integer NOT NULL,
    void_lsn bigint NOT NULL,
    voided_at timestamp NOT NULL,
    PRIMARY KEY (receipt_no, line_no)
);
