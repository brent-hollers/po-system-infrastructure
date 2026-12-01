# Purchasing Dashboard

The new staff dashboard: Vite + React + TypeScript, served at
`https://purchases.smaschool.org/dashboard/` beside the current request form at `/`
until the rebuild replaces it.

All data comes from authenticated n8n webhooks under `/webhook/dashboard-api/`
([ADR-0001](../docs/adr/0001-n8n-only-with-database-enforced-status-rules.md)). The browser
sends the Google ID token as `Authorization: Bearer <token>`; every webhook passes it to the
**Dashboard - Verify Sign-In** sub-workflow (see [workflows/README.md](../workflows/README.md)),
which rejects anything that isn't a valid, verified `@smaschool.org` sign-in for this app and
resolves the user's roles from Postgres with `roles_for(email)`.

## Develop

```powershell
cd dashboard; npm install; npm run dev
```

Opens on `http://localhost:5173/dashboard/` and talks to the production n8n webhooks. One-time
setup for local sign-in: add `http://localhost:5173` to **Authorized JavaScript origins** on the
OAuth client in Google Cloud Console (APIs & Services → Credentials). The webhook already
allows that origin for CORS.

To point at a different n8n or OAuth client, set `VITE_DASHBOARD_API_URL` or
`VITE_GOOGLE_CLIENT_ID` (e.g. in `dashboard/.env.local`). Both are public values.

## Build and deploy

`npm run build` type-checks and writes `dist/`. The **Deploy Frontend** GitHub Action builds
on every PR that touches `dashboard/`, and on push to `main` syncs `dist/` to
`s3://<bucket>/dashboard/` (hashed assets cached for a year, `index.html` never cached).
A CloudFront Function (`infrastructure/modules/frontend`) serves `/dashboard/index.html` for
`/dashboard/` and any route under it.

## Manual smoke checklist

After deploying the dashboard, importing the workflows and running the migrations on RDS:

- [ ] Signed out, `curl -i https://api.purchases.smaschool.org/webhook/dashboard-api/me` returns **401**
- [ ] Same with `-H "Authorization: Bearer nonsense"` returns **401**
- [ ] Open `/dashboard/` and sign in with a personal (non-school) Google account: it is refused
- [ ] Sign in as a staff member with no role assignment: name, email and **Requester** only
- [ ] Sign in as the Principal (clf@): **Principal** and **Requester**
- [ ] Sign out returns to the sign-in screen and doesn't silently sign back in
- [ ] `/` still shows the current request form
