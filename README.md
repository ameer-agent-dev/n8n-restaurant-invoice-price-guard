# Restaurant Supplier Invoice & Food-Cost Price-Creep Guard (n8n)

Automated supplier invoice auditing and food-cost variance detection built for a 2-location neighborhood restaurant group processing 25–35 vendor invoices per week. Connects Gmail, WhatsApp Business Cloud, Google Drive, Vision/OpenAI, PostgreSQL 14+, Google Sheets, and Slack to eliminate 4–6 hours/week of manual entry and catch $6.8k–$11.3k/year in silent vendor price creep, shrinkflation, and misapplied credit memos.

## Why This Pipeline Exists

Kitchen managers receive invoices as a messy mix of distributor PDFs emailed to accounting and wrinkled delivery sheets photographed on the loading dock over WhatsApp. Manual spreadsheet entry missed gradual 7%–14% per-pound protein price creep, case-pack shrinkflation, and credit memos printed as `(50.00)` instead of `-50.00`. Full restaurant ERP platforms ($350+/month per location) added more data-entry overhead than they saved, while naive OCR scripts silently invented math when a greasy photo blurred a digit.

## Architecture Overview

![Restaurant Invoice Guard Orchestrator](assets/01-orchestrator-overview.png)

| Workflow File | Display Name | Role |
|---|---|---|
| `workflows/01-invoice-intake-orchestrator.json` | Restaurant Invoice Guard — Intake Orchestrator | Polls Gmail every 5 min, verifies WhatsApp `X-Hub-Signature-256` webhooks, splits attachments, and logs approved invoices + heartbeat |
| `workflows/02-archive-and-dedupe-gate.json` | Invoice Archive & Two-Layer Dedupe Gate | Rejects <25KB logos, archives raw binaries to Drive, enforces binary SHA-256 (`PRE_EXTRACTION`) and logical-key (`POST_EXTRACTION`) dedupe |
| `workflows/03-vision-line-item-extractor.json` | Vision Invoice Extractor & Manual Queue | Enforces `<= 10` page cap, extracts raw-string line items (`45s` timeout, 3 retries), strips card/bank digits, routes failures to Drive manual queue |
| `workflows/04-catch-weight-price-audit.json` | Catch-Weight Math & 90-Day Price Audit | Runs `qty_milli` catch-weight math (±1¢), credit-memo sign parsing, UOM normalization, and bidirectional ±5% 90-day baseline checks |
| `workflows/05-owner-review-and-dispute-drafts.json` | Owner Exception Review & Vendor Dispute Drafts | Sends Slack/WhatsApp exception cards, locks signed owner decisions atomically, and saves vendor disputes strictly as Gmail Drafts |
| `workflows/06-error-alerts-and-daily-watchdog.json` | Invoice Pipeline Error Handler & Daily Watchdog | Enforces 60-min error cooldown and checks `restaurant_invoice_guard` daily at 7:00 AM for >24h ingestion silence |

## Strict Separation: Vision Transcription vs. Ledger Math

| Vision / LLM Scope | JavaScript & PostgreSQL Scope |
|---|---|
| Transcribing supplier PDFs and kitchen photos into raw string JSON fields | Rejecting <25KB signature images and deduplicating by binary SHA-256 and `(vendor_norm, invoice_no, invoice_date)` |
| Drafting polite vendor dispute emails saved only to Gmail Drafts | Fixed-point catch-weight arithmetic (`qty_milli = Math.round(qty * 1000)` with ±1¢ tolerance) and credit-note `(50.00) -> -5000` parsing |
| — | Footer fee/tax/deposit reconciliation, pack-size UOM normalization, and 90-day rolling ±5% variance detection |
| — | Quarantining any line-item arithmetic mismatch (`hallucinationDetected: true`, `QUARANTINED_MATH_ERROR`) with zero auto-correction |

## Sub-Workflow Highlights

### Vision Invoice Extractor & Manual Queue (`03-vision-line-item-extractor.json`)

![Vision Invoice Extractor and Manual Queue](assets/02-vision-extractor-fallback.png)

Documents over 10 pages or illegible kitchen photos never stall the pipeline or fabricate numbers. After `02-archive-and-dedupe-gate.json` archives the unmodified file to Google Drive and confirms it is not a duplicate, the extractor transcribes raw strings with three retries and scrubs bank/card patterns before passing data onward. Failures drop directly into `Manual_Review_Queue` with an owner alert.

### Catch-Weight Math & 90-Day Price Audit (`04-catch-weight-price-audit.json`)

![Catch-Weight Math and 90-Day Price Audit](assets/03-catch-weight-price-audit.png)

Because one equation (`qty × unit_price = line_total`) has three unknowns, a Vision misread (such as `3 × $19.99 = $65.00`) can never be safely guessed by code or an LLM. Any mismatch beyond ±1¢ immediately sets `QUARANTINED_MATH_ERROR`, writes an immutable snapshot to `invoice_audits`, and hands the invoice to the owner. Valid catch-weight lines (e.g., `42.35 lb × $11.49 = $486.60`) are compared against the 90-day rolling normalized unit cost in `invoice_lines`.

### Owner Exception Review & Vendor Dispute Drafts (`05-owner-review-and-dispute-drafts.json`)

![Owner Exception Review and Vendor Dispute Drafts](assets/04-owner-review-dispute-drafts.png)

Flagged variances and math quarantines send an interactive exception card plus a WhatsApp ping. Signed owner callbacks return `200 OK` immediately and lock the audit row (`PENDING_REVIEW -> RESOLVED`) in PostgreSQL. Selecting `draft_dispute` prepares a Gmail Draft for the owner to review and hit Send manually—no automated email ever leaves for a supplier unreviewed.

## Installation & Dry-Run Steps

1. **Initialize PostgreSQL 14+:**
   ```bash
   psql "$DATABASE_URL" -f sql/schema.sql
   ```
   Provisions `invoice_ledger`, `invoice_lines`, `invoice_audits`, `error_cooldowns`, and `pipeline_heartbeats`.
2. **Import workflows `02`–`06` before `01`:**
   Import `workflows/02-*.json` through `workflows/06-*.json`, replace the `REPLACE_WITH_*_WORKFLOW_ID` tokens inside `workflows/01-invoice-intake-orchestrator.json`, and assign `06-error-alerts-and-daily-watchdog.json` as Error Workflow on `01`–`05`.
3. **Configure credentials & placeholders:**
   Set your Drive folder IDs (`REPLACE_WITH_ARCHIVE_FOLDER_ID`, `REPLACE_WITH_MANUAL_QUEUE_FOLDER_ID`), Google Sheet ID (`REPLACE_WITH_SHEET_ID`), and alert email addresses, then attach Gmail, WhatsApp, Drive, Vision/OpenAI, Slack, SMTP, and PostgreSQL credentials.
4. **Validate with sample invoices before enabling triggers:**
   Keep `01`–`05` inactive while pinning a catch-weight protein invoice (+11% variance) and an intentional math-mismatch payload to confirm `NEEDS_REVIEW` and `QUARANTINED_MATH_ERROR` routing without touching live sheets or email.

## Implementation Notes

- Both `01-invoice-intake-orchestrator.json` and `06-error-alerts-and-daily-watchdog.json` share the `restaurant_invoice_guard` heartbeat key in `pipeline_heartbeats`.
- All exported workflow JSONs have credentials, instance metadata, and webhook IDs stripped.
