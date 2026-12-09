# Multi-Vendor Restaurant Supplier Invoice & Food-Cost Price-Creep Guard (n8n + Postgres)

Automates supplier invoice ingestion, catch-weight math verification, and 90-day unit-cost price-creep detection for a 2-location restaurant group processing 25–35 invoices per week across Gmail, WhatsApp Business Cloud, Google Drive, Vision LLM, Slack, Google Sheets, and PostgreSQL. Keeps AI strictly limited to transcribing raw PDF/photo strings and drafting Gmail dispute drafts (never auto-sent) while deterministic JavaScript and Postgres run fixed-point math, anti-hallucination checks, and owner approval locks.

## The Problem This Solves

A 2-location restaurant group typically receives 25 to 35 supplier invoices a week—some as clean PDFs emailed to an AP inbox, others as crumpled thermal delivery slips photographed on WhatsApp by kitchen managers at 6 AM. Auditing those manually takes 4 to 6 hours a week, so most operators stop checking line-item prices and only look at the invoice total.

That blind spot quietly leaks $6,800 to $11,300 per year through four recurring issues:
- **Silent vendor price creep:** A protein or produce SKU creeps up 6%–14% over two months without a price-change notice.
- **Shrinkflation via pack-size changes:** The case price stays flat, but the pack drops from `40 lb` to `35 lb`, raising true per-pound food cost.
- **Catch-weight rounding and misapplied credit memos:** Variable-weight deliveries (`42.35 lb x $11.49`) or parenthesized credits `(50.00)` get keyed as positive charges or miscalculated.
- **Duplicate billing and revised invoices:** The same PDF gets forwarded twice, or a supplier sends a revised invoice under the same invoice number.

Restaurant AP SaaS platforms ($300–$500/month per location) still struggle with WhatsApp photo intake and lock historical unit-cost baselines inside proprietary portals. This workflow suite archives every raw file untouched in Google Drive, verifies every line item in PostgreSQL, and flags only genuine discrepancies to the owner.

## System Architecture

![Restaurant Invoice Price Guard Architecture Overview](assets/01-architecture-overview.png)

| Workflow | Role | Trigger / Invocation |
|---|---|---|
| `MW00` — `MW00-restaurant-invoice-guard-orchestrator.json` | Polls the AP Gmail inbox and verifies raw-body Meta `X-Hub-Signature-256` WhatsApp webhooks (`200 OK`), splits multi-attachment emails, runs `SW01` -> `SW02` -> `SW01` -> `SW03`, and routes clean invoices to Postgres/Sheets or exceptions to `SW04`. | Gmail Trigger (5m) + Webhook `POST /webhook/whatsapp-invoice-intake` |
| `SW01` — `SW01-invoice-ingestion-two-layer-dedupe-gate.json` | Runs two phases: `PRE_EXTRACTION` drops `<25KB` email logos, archives untouched originals in Google Drive (`convertToGoogleDocument: false`), and dedupes by binary SHA-256; `POST_EXTRACTION` checks logical `(vendor, invoice_no, date)` and flags revised invoices. | Sub-workflow (`MW00`) |
| `SW02` — `SW02-vision-invoice-extractor-manual-queue-fallback.json` | Rejects `>10`-page packets to a `Manual_Review_Queue` folder, calls Vision LLM with a raw-string line-item schema (45s timeout, 3 retries), and strips bank/card strings before returning. | Sub-workflow (`MW00`) |
| `SW03` — `SW03-deterministic-catch-weight-math-90d-baseline.json` | Queries the 90-day rolling normalized unit-cost baseline from Postgres, runs `qty_milli = Math.round(qty * 1000)` fixed-point math (±1 cent tolerance), parses `(50.00)` credits, reconciles footer taxes/fees/deposits, checks bidirectional ±5% variance, and quarantines math mismatches. | Sub-workflow (`MW00`) |
| `SW04` — `SW04-owner-hitl-draft-only-vendor-dispute.json` | Sends discrepancy cards to WhatsApp/Slack/Gmail, verifies signed owner action webhooks, acquires an atomic `PENDING_REVIEW -> RESOLVED` lock, and creates Gmail **Drafts** for vendor disputes (never auto-sends). | Sub-workflow (`MW00`) + Webhook `POST /webhook/invoice-owner-action` |
| `SW05` — `SW05-global-error-handler-daily-watchdog.json` | Captures pipeline errors with SHA-256 fingerprinting and 60-minute cooldown, plus a daily `07:00` watchdog that alerts only if >24 hours pass with zero healthy runs. | Error Trigger + Daily 07:00 Schedule |

## Where AI Stops & Deterministic Code Takes Over

| Vision / LLM Responsibility (`SW02` & `SW04` Draft Copy) | Deterministic Code + PostgreSQL (`SW01`, `SW03`, `SW04`, `MW00`) |
|---|---|
| Transcribing PDFs and kitchen photos into raw string line items (`qty_raw`, `uom_raw`, `unit_price_raw`, `line_total_raw`) | Filtering `<25KB` email signature logos and hashing raw binaries (SHA-256) before spending any Vision tokens |
| Drafting a concise vendor dispute email saved strictly to Gmail Drafts | Running `qty_milli` fixed-point catch-weight math (±1 cent) and credit-note sign parsing (`(50.00) -> -5000`) |
| — | Enforcing the **1-Equation / 3-Unknowns Anti-Hallucination Rule**: any math mismatch sets `hallucinationDetected: true` and `QUARANTINED_MATH_ERROR` without auto-correcting extracted numbers |
| — | Normalizing pack-size UOMs and checking bidirectional `|variancePct| > 5%` against the 90-day Postgres rolling baseline |
| — | Escaping spreadsheet formula prefixes (`^[=+\-@]`) and locking owner review actions atomically |

## Walkthrough With Workflow Overviews

### 1. Vision Invoice Extractor & Manual Queue Fallback (`SW02`)

![Vision Invoice Extractor and Manual Queue Fallback Overview](assets/02-stage-intake-guardrail.png)

After `MW00` and `SW01` verify WhatsApp `X-Hub-Signature-256` signatures, drop <25KB logos, and run two-layer binary/logical deduplication, `SW02` checks `pages <= 10` and transcribes PDFs or kitchen photos into raw-string JSON line items (`45s` timeout, 3 retries, dedicated error output). Bank and card patterns are scrubbed before anything leaves the stage, and oversized or unreadable documents route to `Manual_Review_Queue` in Google Drive with an alert instead of guessing.

### 2. Deterministic Catch-Weight Math & 90-Day Baseline Engine (`SW03`)

![Deterministic Catch-Weight Math and 90-Day Baseline Engine](assets/03-stage-deterministic-engine.png)

`SW03` pulls the 90-day rolling normalized unit cost for each SKU from `invoice_lines`, then verifies every extracted line item in integer cents and milli-quantities (`qty_milli`). If a Vision model misreads `qty: 3` at `$19.99` as `$65.00`, the engine refuses to guess which number is wrong—it sets `hallucinationDetected: true`, writes an immutable snapshot to `invoice_audits`, and quarantines the invoice for human eyes.

### 3. Owner HITL & Draft-Only Vendor Dispute (`SW04`)

![Owner HITL and Draft-Only Vendor Dispute](assets/04-stage-hitl-approval.png)

Flagged invoices (`NEEDS_REVIEW` or `QUARANTINED_MATH_ERROR`) trigger an exception card with exact line-item deltas. When the owner clicks Approve, Draft Dispute, or Quarantine, `SW04` verifies the signed callback and atomically locks the audit row (`PENDING_REVIEW -> RESOLVED`). Choosing `draft_dispute` generates a Gmail Draft for the owner to review and hit Send manually—no automated email ever goes directly to a supplier.

## Setup & Safe Testing (Mock Data First)

1. **Apply the PostgreSQL schema:**
   ```bash
   psql "$DATABASE_URL" -f sql/schema.sql
   ```
   Creates `invoice_ledger`, `invoice_lines`, `invoice_audits`, `error_cooldowns`, and `pipeline_heartbeats`.
2. **Import sub-workflows first, then `MW00`:**
   Import `workflows/SW01-*.json` through `workflows/SW05-*.json`, record their n8n workflow IDs, then import `workflows/MW00-*.json`.
3. **Replace workflow ID placeholders & wire Error Workflow:**
   Replace every `REPLACE_WITH_S2_SW0X_WORKFLOW_ID` token in `MW00` and attach `S2-SW05` as the Error Workflow in Settings for `MW00` and `SW01`–`SW04`.
4. **Bind credentials:**
   Connect PostgreSQL, Gmail OAuth2, Google Drive OAuth2, WhatsApp Business Cloud, Slack API, OpenAI API, and SMTP credentials. Keep `MW00` and `SW01`–`SW04` **inactive** during testing.
5. **Run safe mock-data dry runs:**
   Pin synthetic payloads on the trigger nodes with external sends disabled:
   - **Valid catch-weight price creep:** `42.35 lb x $11.49 = $486.60` (+11.2% above 90-day baseline) -> passes math check, flags `NEEDS_REVIEW`, and routes to `SW04`.
   - **Adversarial Vision hallucination:** `qty: 3`, `unit_price: "19.99"`, `line_total: "65.00"` -> triggers `hallucinationDetected: true` and `QUARANTINED_MATH_ERROR` with zero auto-overwrite.

## Notes

- Built for n8n (`executionOrder: "v1"`) and PostgreSQL 14+.
- All exported workflow JSONs use placeholder credentials and workflow IDs; no live tokens or personal addresses are present.
- MIT License.
