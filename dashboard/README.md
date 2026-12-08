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

## Pages

| Path | Who | What |
|------|-----|------|
| `/dashboard/` | everyone | **My requests**: the signed-in user's Purchase Requests and their status |
| `/dashboard/requests/new` | everyone | The request form. Request Type choice (Direct Purchase only, for now), a Vendor from the list, Line Items each with its own Account (a Split Request; all Accounts must share one Department), shipping and tax |
| `/dashboard/requests/<id>` | anyone allowed to see it | Line Items with each one's Account, Vendor, total, the Approval Chain (who has approved, Returned or Declined, when, and who's next) and a status timeline with Return notes and Decline reasons; **Approve**, **Return** (note required) and **Decline** (reason required) when it's waiting on you; **Edit and resubmit** for the Requester when it's Returned. Every email links here |
| `/dashboard/requests/<id>/edit` | the Requester, while Returned | The request form, filled in from the request (each Line Item on its own Account), with the approver's note above it; **Resubmit request** |
| `/dashboard/queue` | Principal, Department Approvers | **Waiting on me**: requests whose current Approval Chain step is you |
| `/dashboard/department` | Department Approvers | Every request for the Department you approve for, past and present (the tab is named for the Department, e.g. **Fine Arts**) |
| `/dashboard/all` | Principal, Accounts Payable, Admin | **All requests** with their current status, filtered by status, Request Type, Department, Vendor and submitted date; each opens to its full status history |
| `/dashboard/to-order` | Accounts Payable | **To order**: approved Direct Purchases to buy on the school card, oldest approval first |
| `/dashboard/awaiting-receipt` | Accounts Payable | **Not yet Received**: Ordered requests not yet Received, the longest-waiting first, with how long each has waited |

On a request's page, **Mark Ordered**, **Mark Received** and **Mark Closed** (with an optional note)
appear when the database says the signed-in user may make that move: Ordered and Closed for
Accounts Payable, Received for the Requester or Accounts Payable.

The dashboard checks nothing that matters: who can see or approve a request is decided by the
database, and a page shows "not found" for a request the user may not see.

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

## Manual smoke checklist: sign-in (#3)

After deploying the dashboard, importing the workflows and running the migrations on RDS:

- [ ] Signed out, `curl -i https://api.purchases.smaschool.org/webhook/dashboard-api/me` returns **401**
- [ ] Same with `-H "Authorization: Bearer nonsense"` returns **401**
- [ ] Open `/dashboard/` and sign in with a personal (non-school) Google account: it is refused
- [ ] Sign in as a staff member with no role assignment: name, email and **Requester** only
- [ ] Sign in as the Principal (clf@): **Principal** and **Requester**
- [ ] Sign out returns to the sign-in screen and doesn't silently sign back in
- [ ] `/` still shows the current request form

## Manual smoke checklist: Direct Purchase (#4)

After applying the migration, importing the workflows (see [workflows/README.md](../workflows/README.md#import-one-time))
and loading the smoke fixtures (a **Smoke Test** Department with no Department Approver, Account
`SMOKE-100` and **Smoke Test Vendor**):

```powershell
./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-direct-purchase.sql
```

- [ ] As a staff member with no roles, **New request** shows the three Request Types with only
      Direct Purchase selectable
- [ ] Submit a Direct Purchase on `SMOKE-100` / Smoke Test Vendor with two Line Items, shipping and tax:
      the page shows a Request Number `PR-FY27-NNNN`, **Awaiting Principal**, and the right total
- [ ] **My requests** lists it; the timeline shows *Submitted* and *Waiting on the Principal*
- [ ] clf@ receives one email that links to `/dashboard/requests/<id>`; the email has no approve
      link, and opening it signed out asks for sign-in
- [ ] As another staff member, opening that link shows **Request not found**
- [ ] As clf@, **Waiting on me** lists the request; its page shows Line Items, Account, Vendor,
      total and history, and an **Approve** button
- [ ] As Accounts Payable (pdelpilar@), the request opens but has no **Approve** button; forcing
      `POST dashboard-api/record-decision` with their token returns **403**
- [ ] clf@ clicks **Approve**: status **Approved**, it leaves **Waiting on me**
- [ ] Back as the Requester, the timeline shows *Approved* by clf@ with the time

Before cutover (#18), delete the smoke requests and reset `request_number_counter` so real
requests start at `PR-FY27-0001`.

## Manual smoke checklist: Department Approver chains (#5)

After applying the migration (`./db/migrate-rds.ps1 -Action up`) and loading the smoke fixtures
(Accounts `SMOKE-FA-100` in Fine Arts and `SMOKE-ATH-100` in Athletics, and **Smoke Test Vendor**):

```powershell
./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-department-approvers.sql
```

The fixture prints each smoke Account's Department Approver and Principal; check they are rmiller@
(Fine Arts), bschmitz@ (Athletics) and clf@. No workflow needs re-importing for #5.

- [ ] As a staff member with no roles, submit a Direct Purchase on `SMOKE-FA-100`: status
      **Awaiting Department Approver**; the Approval Chain on its page lists the Department Approver
      (rmiller@, *Waiting*) then the Principal (clf@, *Not yet*)
- [ ] rmiller@ receives one email linking to `/dashboard/requests/<id>`; clf@ receives nothing yet
- [ ] As clf@, the request is **not** in **Waiting on me**; opening it shows no **Approve** button
- [ ] As bschmitz@ (Athletic Director), opening the link shows **Request not found**
- [ ] As rmiller@, **Waiting on me** lists it; **Approve**: status **Awaiting Principal**, it leaves
      rmiller@'s queue
- [ ] clf@ now receives one email linking to the request
- [ ] As clf@, **Waiting on me** lists it; its page shows the Department Approver *Approved* with
      the time in the Approval Chain, and *Approved by … · Department Approver* in the timeline
- [ ] clf@ clicks **Approve**: status **Approved**; the Requester's page shows both approvals
- [ ] As rmiller@, the **Fine Arts** tab lists every Fine Arts request, including the approved one,
      and no Athletics or Smoke Test requests
- [ ] Submit one on `SMOKE-ATH-100`: it goes to bschmitz@ first; as bschmitz@, the **Athletics** tab
      lists it and no Fine Arts requests
- [ ] As a staff member with no roles, or as clf@, there is no Department tab

Before cutover (#18), deactivate the smoke Accounts
(`UPDATE account SET active = false WHERE code LIKE 'SMOKE-%'`), delete the smoke requests and
reset `request_number_counter`.

## Manual smoke checklist: Decline and Return (#6)

After applying the migration (`./db/migrate-rds.ps1 -Action up`), make sure the #5 smoke fixtures
are loaded (safe to run again): Accounts `SMOKE-FA-100` (Fine Arts → rmiller@) and
`SMOKE-ATH-100` (Athletics → bschmitz@), and **Smoke Test Vendor**.

```powershell
./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-department-approvers.sql
```

Re-import **Purchasing - Notify** and import the new **Dashboard API - Resubmit Request**, then
switch both to Active (see [workflows/README.md](../workflows/README.md)).

**Return, then resubmit, then approve**

- [ ] As a staff member with no roles (the Requester), submit a Direct Purchase on `SMOKE-FA-100`
      for $100
- [ ] As rmiller@, open it and **Approve**: status **Awaiting Principal**
- [ ] As clf@, open it: **Approve**, **Return** and **Decline** are offered. Click **Return**; the
      **Return for changes** button stays disabled until a note is typed. Type "Please get a
      cheaper quote" and click **Return for changes**: status **Returned**; the page shows
      *Returned for changes by …* with the note; the request leaves clf@'s **Waiting on me**
- [ ] The Requester receives one email, *Changes needed: PR-…*, quoting the note, with an
      **Edit and resubmit on the dashboard** button linking to `/dashboard/requests/<id>`; the
      email has no approve, decline or reply-to-act option
- [ ] As the Requester, the page shows the note and an **Edit and resubmit** button. As clf@ or
      rmiller@ it shows no such button
- [ ] Click **Edit and resubmit**: the form is filled in with the request; the note is shown above
      it. Change the unit price to $80 and **Resubmit request**: back on the request page, status
      **Awaiting Principal**, same Request Number, total $80; the timeline shows *Returned for
      changes* (with the note) then *Resubmitted*; the Approval Chain still shows rmiller@ *Approved*
- [ ] clf@ receives one email, *Resubmitted for approval: PR-…*; rmiller@ receives nothing
- [ ] As clf@, **Approve**: status **Approved**

**Return, then resubmit to another Department (the chain restarts)**

- [ ] Submit another on `SMOKE-FA-100`; as rmiller@, **Return** it with a note
- [ ] As the Requester, **Edit and resubmit**, change the Account to `SMOKE-ATH-100` and resubmit:
      status **Awaiting Department Approver**, Department **Athletics**; the Approval Chain is
      bschmitz@ (*Waiting*) then clf@; the timeline's *Resubmitted* entry says the Department
      changed and the chain starts again
- [ ] bschmitz@ receives an *Approval needed* email; rmiller@ receives nothing, and opening the
      link as rmiller@ now shows **Request not found**

**Decline**

- [ ] Submit another on `SMOKE-FA-100`. As clf@, opening it shows no decision buttons (it is
      rmiller@'s step)
- [ ] As rmiller@, click **Decline**: the **Decline** submit button stays disabled until a reason is
      typed. Type "Not in this year's budget" and submit: status **Declined**; the page shows
      *Declined by …* with the reason; the Approval Chain shows rmiller@ *Declined* and the timeline
      *Declined* with the reason
- [ ] The Requester receives one email, *Declined: PR-…*, quoting the reason and linking to the
      request; clf@ receives nothing
- [ ] No one is offered **Approve**, **Return**, **Decline** or **Edit and resubmit** on it any more
- [ ] Reply to any of these emails with "decline": nothing happens to any request

Before cutover (#18), delete the smoke requests and reset `request_number_counter` (as for #5).

## Manual smoke checklist: Split Requests (#7)

After loading the #5 smoke fixtures and this one (adds Account `SMOKE-FA-200` in Fine Arts beside
`SMOKE-FA-100`):

```powershell
./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-split-request.sql
```

No migration or workflow re-import is needed for #7: the database already took an Account per
Line Item; only the dashboard form changed.

- [ ] On **New request**, each Line Item has its own **Account** list; **Add Line Item** starts the
      new line on the previous line's Account
- [ ] Choose `SMOKE-FA-100` on one Line Item and `SMOKE-ATH-100` on another: the form says the
      Accounts belong to different Departments (Athletics, Fine Arts) and to submit one request per
      Department, and **Submit request** is disabled
- [ ] Change the second line to `SMOKE-FA-200`: the form shows *Department: Fine Arts · split across
      2 Accounts*; submit: status **Awaiting Department Approver**
- [ ] The request page lists each Line Item with its own Account (`SMOKE-FA-100`, `SMOKE-FA-200`)
      and the total of both
- [ ] As rmiller@, the request is in **Waiting on me** and its page shows each Line Item's Account;
      **Approve**
- [ ] As clf@, the page shows each Line Item's Account; **Approve**: status **Approved**
- [ ] As Accounts Payable (pdelpilar@), the approved request opens and shows each Line Item's Account
- [ ] As rmiller@, **Return** a new two-Account Fine Arts request; as the Requester, **Edit and
      resubmit** shows each Line Item on its own Account (`SMOKE-FA-100`, `SMOKE-FA-200`); resubmit
      without changes: it goes back to rmiller@ with both Accounts kept

## Manual smoke checklist: Direct Purchase fulfilment (#8)

After applying the migration (`./db/migrate-rds.ps1 -Action up`), importing
`Dashboard API - Update Status.json` and re-importing `Purchasing - Notify.json` (see
[workflows/README.md](../workflows/README.md#import-one-time)), with the smoke fixtures from #4 loaded:

- [ ] As a staff member with no roles, submit a Direct Purchase on `SMOKE-100`; clf@ approves it
- [ ] The Requester receives one **Approved** email linking to `/dashboard/requests/<id>`
- [ ] As Accounts Payable (pdelpilar@), **All requests** lists it as **Approved**; the Status, Request
      Type, Department, Vendor and date filters each narrow the list, and **Clear filters** restores it
- [ ] **To order** lists it with *Approved … · N days ago*
- [ ] As the Requester, its page shows no **Mark Ordered** button; forcing
      `POST dashboard-api/update-status` `{ "requestId": <id>, "status": "ordered" }` with their token returns **403**
- [ ] As Accounts Payable, forcing `{ "status": "received" }` returns **409** (*… is Approved, so it can't be marked Received*)
- [ ] As Accounts Payable, type a note and click **Mark Ordered**: status **Ordered**; it leaves **To order**
      and appears in **Not yet Received**
- [ ] The Requester receives one **Ordered** email quoting the note, linking to the request
- [ ] As clf@, the request shows no **Mark Received** button
- [ ] As the Requester, click **Mark Received**: status **Received**; it leaves **Not yet Received**
- [ ] As Accounts Payable, click **Mark Closed**: status **Closed**; no buttons remain, and forcing
      `{ "status": "ordered" }` returns **409**
- [ ] The timeline shows *Submitted*, *Approved*, *Ordered* (with the note), *Received* and *Closed*,
      each with who and when
