-- ============================================================================
-- Suite 2: Multi-Vendor Restaurant Supplier Invoice & Food-Cost Price-Creep Guard
-- Target RDBMS: PostgreSQL 16+
-- Monetary values stored as integer cents (BIGINT); catch-weight quantities as
-- fixed-point milli-units (qty_milli = Math.round(qty * 1000)).
-- ============================================================================

CREATE TABLE IF NOT EXISTS invoice_ledger (
    id                 BIGSERIAL PRIMARY KEY,
    binary_hash        TEXT NOT NULL UNIQUE,
    logical_key        TEXT NOT NULL UNIQUE,
    vendor_norm        TEXT NOT NULL,
    invoice_no         TEXT NOT NULL,
    invoice_date       DATE NOT NULL,
    grand_total_cents  BIGINT NOT NULL,
    status             TEXT NOT NULL CHECK (
        status IN (
            'INGESTED',
            'AUTO_APPROVED',
            'NEEDS_REVIEW',
            'QUARANTINED_MATH_ERROR',
            'MANUAL_REVIEW_QUEUE',
            'DISPUTE_DRAFTED',
            'RESOLVED'
        )
    ),
    drive_url          TEXT,
    sheet_row_index    INTEGER,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_invoice_ledger_vendor_date
    ON invoice_ledger (vendor_norm, invoice_date DESC);

CREATE TABLE IF NOT EXISTS invoice_lines (
    id                         BIGSERIAL PRIMARY KEY,
    invoice_id                 BIGINT NOT NULL REFERENCES invoice_ledger(id) ON DELETE CASCADE,
    vendor_norm                TEXT NOT NULL,
    sku                        TEXT NOT NULL,
    uom_norm                   TEXT NOT NULL,
    qty_milli                  BIGINT NOT NULL,
    unit_price_cents           BIGINT NOT NULL,
    normalized_unit_cost_cents BIGINT NOT NULL,
    line_total_cents           BIGINT NOT NULL,
    logged_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_invoice_lines_baseline_90d
    ON invoice_lines (vendor_norm, sku, uom_norm, logged_at DESC);

CREATE TABLE IF NOT EXISTS invoice_audits (
    logical_key        TEXT PRIMARY KEY,
    raw_llm_json       JSONB NOT NULL DEFAULT '{}'::jsonb,
    discrepancies_json JSONB NOT NULL DEFAULT '[]'::jsonb,
    status             TEXT NOT NULL CHECK (
        status IN ('PENDING_REVIEW', 'AUTO_APPROVED', 'QUARANTINED_MATH_ERROR', 'RESOLVED')
    ),
    resolved_by        TEXT,
    resolved_at        TIMESTAMPTZ,
    created_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS error_cooldowns (
    fingerprint        TEXT PRIMARY KEY,
    last_alerted_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    occurrence_count   INTEGER NOT NULL DEFAULT 1,
    last_workflow      TEXT,
    last_error_summary TEXT
);

CREATE TABLE IF NOT EXISTS pipeline_heartbeats (
    service_name TEXT PRIMARY KEY,
    last_ok_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status       TEXT NOT NULL DEFAULT 'OK'
);
