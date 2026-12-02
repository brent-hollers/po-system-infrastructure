# n8n Workflows

## Import / Export

To export a workflow from a running n8n instance:

```bash
n8n export:workflow --id=<workflow-id> --output=workflows/po-approval-workflow.json
```

To import into a new n8n instance:

```bash
n8n import:workflow --input=workflows/po-approval-workflow.json
```

## Workflows

| File | Description |
|------|-------------|
| `po-approval-workflow.json` | Three-stage PO approval: Department Head → Principal → Finance |
| `Dashboard - Verify Sign-In.json` | Sub-workflow every dashboard webhook calls first: verifies the Google ID token and resolves roles from Postgres |
| `Dashboard API - Me.json` | `GET /webhook/dashboard-api/me`: the signed-in user's name and roles |
| `Dashboard API - Form Options.json` | `GET dashboard-api/form-options`: active Accounts and Vendors for the request form |
| `Dashboard API - Submit Request.json` | `POST dashboard-api/submit-request`: the `submit-request` workflow; submits a Purchase Request, then emails the first approver |
| `Dashboard API - Record Decision.json` | `POST dashboard-api/record-decision`: the `record-decision` workflow; Approve (Return/Decline come with #6), then emails the next approver if any |
| `Dashboard API - Requests.json` | `GET dashboard-api/requests?scope=mine\|awaiting-me\|department`: "My requests", the approver's queue, or a Department Approver's Department list |
| `Dashboard API - Request.json` | `GET dashboard-api/request?id=N`: one request with Line Items, Vendor, Approval Chain and history; 404 if the user may not see it |
| `Purchasing - Notify.json` | The `notify` sub-workflow: renders a templated email that links to the dashboard and sends it with Gmail |

## Dashboard webhooks

Every dashboard webhook lives under `dashboard-api/`, takes the Google ID token as
`Authorization: Bearer <token>`, and starts with an **Execute Workflow** node calling
**Dashboard - Verify Sign-In** with `authorization = {{ $json.headers.authorization }}`.
The sub-workflow returns either

```json
{ "ok": true, "user": { "email": "…", "name": "…", "picture": "…" },
  "roles": [{ "role": "requester", "departmentId": null, "departmentName": null }] }
```

or `{ "ok": false, "reason": "…" }`, on which the webhook must respond **401**. Roles come
from the `roles_for(email)` database function — never hard-code an email in a workflow.

The sub-workflow asks Google's `tokeninfo` endpoint to check the token's signature and expiry,
then requires that it was issued to the dashboard's OAuth client, for a verified
`@smaschool.org` account. The client ID and domain are constants in its **Check Token Claims**
node; change them there if the OAuth client changes.

### No rules in workflows

Webhooks never decide anything themselves (ADR-0001). Each one calls a single database
function as the signed-in user's email — `submit_request`, `record_decision`, `list_requests`,
`get_request`, `form_options` — and passes the result on. Who may see or approve a request, the
Request Number, the Approval Chain, and every status change are decided inside Postgres; no
workflow runs an `UPDATE` (a trigger refuses direct status updates anyway). The functions return
who to email (`notify: [{ email, name, reason }]`) and the workflow only sends it.

When the database refuses a call, its message is written for staff, so the webhook returns it as
`{ "error": "…" }`: **403** for "only the current approver", **404** for a request the user can't
see, **409** for a request that isn't waiting for approval, **422** for anything else (form checks).

Emails go through **Purchasing - Notify**: it takes `template`, `to`, `toName` and the `request`
(as returned by `get_request`), and every email links to
`https://purchases.smaschool.org/dashboard/requests/<id>`. Emails never carry an action link.

### Import (one time)

1. Import `Dashboard - Verify Sign-In.json` and `Purchasing - Notify.json` first, then the
   `Dashboard API - *.json` workflows.
2. In every **DB - …** node, select the `Purchasing DB` Postgres credential (see
   [db/README.md](../db/README.md#connect-n8n)).
3. In **Gmail - Send** (Notify), select the Gmail credential the current workflow sends from
   (`Gmail account 2`).
4. In every **Verify Sign-In** and **Notify** node, re-select **Dashboard - Verify Sign-In** /
   **Purchasing - Notify** from the list if n8n assigned the sub-workflows new IDs on import.
5. Activate every **Dashboard API - …** workflow. (Sub-workflows don't need activating.)

## Approval Flow Summary

1. **Trigger** — Staff submits a PO request via the frontend form
2. **Department Head** — receives email with Approve / Reject links
3. **Principal** — receives email after DH approval; can approve or reject
4. **Finance** — receives email after Principal approval; final sign-off
5. **Completion** — approved PO is delivered to the configured destination (TBD)
6. **Rejection** — submitter is notified at any stage if rejected
