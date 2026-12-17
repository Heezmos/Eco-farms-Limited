# Ecofarms → DVL Management Hub

## Scope
This integration forwards sales-order, invoice and payment evidence from Ecofarms to the private DVL Management Hub. It deliberately excludes buyer names/contact details, staff identifiers, farmer data and delivery recipient details.

## Currency control
The live Ecofarms schema does not define a currency column on `eco_sales_orders`, `eco_invoices` or `eco_payments`, and `eco_settings` has no configured ledger currency. The outbox therefore sends a null currency and marks payloads `currency_verified: false`. The Management Hub must not include these amounts in currency-specific financial totals until a verified currency mapping is approved and backfilled.

## Components
- Migration: `supabase/migrations/20261202180000_eco_dvl_event_outbox.sql`
- Edge Function: `supabase/functions/dvl-event-dispatch/index.ts`
- Receiver: `https://ixympztcuhbxvgzfgckh.supabase.co/functions/v1/dvl-event-ingest`

Events:
- `eco_sales_orders` → `order.created` / `order.updated`
- `eco_invoices` → `invoice.issued`
- `eco_payments` → `payment.recorded`

The outbox is service-role only, uses atomic `FOR UPDATE SKIP LOCKED` claiming, stable event IDs, batches of 20 and a maximum of 12 attempts. Events are evidence only, not ledger postings.

## Required Edge Function secrets
- `ECOFARMS_DVL_DISPATCH_SECRET`
- `DVL_ECOFARMS_SOURCE_TOKEN`
- `DVL_EVENT_INGEST_URL` = `https://ixympztcuhbxvgzfgckh.supabase.co/functions/v1/dvl-event-ingest`

Supabase injects `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`. Do not expose secrets in browser environment variables or source control.

## Activation
Apply the migration only after reviewing this PR. Deploy the function, configure secrets, register only the source-token SHA-256 hash in Management Hub, enable the source after the receiver allows these event types, then run synthetic acceptance/replay/invalid-token tests. Schedule invocations from a trusted server. No live traffic is enabled by this PR.
