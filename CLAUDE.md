# Aakhil Homes

Free society maintenance web app (installable PWA) for Aakhil Residency, 9 owner-occupied flats. English only. Currency INR, timezone Asia/Kolkata.

## Stack
- Supabase (Postgres, Auth, Storage, pg_cron, Edge Functions), free tier
- React + Vite + TypeScript, mobile-first, hosted on Cloudflare Pages
- Schema and security rules: `schema.sql`

## Roles
- Owner: sees only own flat's bills and payments, plus society totals and expenses.
- Financer: approves or rejects payments, manages charges, late fees and expenses.
- Admin: manages flats, roles and settings; can also manage charges and expenses.
- Admin and financer are both shuklanikhil546@gmail.com for now. Financer must be changeable in the app.

## Rules
- Login: email OTP (6-digit code). No phone OTP (SMS costs money).
- Maintenance Rs 2,000 per flat, billed on the 1st, due on the 10th.
- Late fee: applied automatically, once per overdue bill (default Rs 50). Financer can edit or waive it per flat, and change the default.
- Lift and other one-off costs are ad hoc charge requests.
- Balances count approved payments only.
- Self-approval is allowed only while `allow_self_approval` is true, and is labelled "Self-approved".
- UPI is optional. Show "Pay via UPI" only when `upi_id` is set. No payment gateway, no KYC.
- Never put the Supabase service_role key or SMTP password in frontend code or Git.
- Enforce permissions in the database (RLS), not only in the UI.

## Screens
1. Login
2. My Flat: balance, bills, payment history, "I have paid" form (amount, date, UTR, screenshot)
3. Society: balance, collected, spent, expenses, ad hoc progress
4. Approvals (financer)
5. Manage: charges, late fees, expenses, adjustments, flats, roles, settings

## Build order
1. Supabase setup + login + My Flat + payment submission
2. Approvals
3. Society dashboard, expenses, ad hoc requests
4. Manage screens
5. Email reminders (Edge Function: 3 days before due, on due date, weekly after)
6. PWA install, tests, deploy

## Testing
Test with two owner accounts that neither can read or change the other's data.
