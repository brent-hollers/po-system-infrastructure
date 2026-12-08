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
| `Dashboard API - Record Decision.json` | `POST dashboard-api/record-decision` with `{ requestId, decision: 'approve' \| 'return' \| 'decline', note }`: the `record-decision` workflow. Approve emails the next approver if any; Return (note required) and Decline (reason required) email the Requester |
| `Dashboard API - Resubmit Request.json` | `POST dashboard-api/resubmit-request` with the request form plus `requestId`: the Requester resubmits a Returned request, then the approver it resumes at (or the first approver of a restarted chain) is emailed |
| `Dashboard API - Requests.json` | `GET dashboard-api/requests?scope=mine\|awaiting-me\|department\|all\|to-order\|awaiting-receipt`: "My requests", the approver's queue, a Department Approver's Department list, every request (Principal, Accounts Payable, Admin), or Accounts Payable's "to order" and "Ordered, not yet Received" views |
| `Dashboard API - Update Status.json` | `POST dashboard-api/update-status` with `{ requestId, status: 'ordered' \| 'received' \| 'closed', note? }`: marks a request Ordered or Closed (Accounts Payable) or Received (the Requester or Accounts Payable); Ordered emails the Requester |
| `Dashboard API - Request.json` | `GET dashboard-api/request?id=N`: one request with Line Items, Vendor, Approval Chain and history; 404 if the user may not see it |
| `Dashboard API - Reference Data.json` | `GET dashboard-api/reference-data`: every Account, Department and Vendor, inactive included (Accounts Payable) |
| `Dashboard API - Save Reference Data.json` | `POST dashboard-api/save-reference-data` `{ kind, record }`: add or edit an Account, Department or Vendor (Accounts Payable) |
| `Dashboard API - Role Assignments.json` | `GET dashboard-api/role-assignments`: who holds each role (Admin) |
| `Dashboard API - Change Role Assignment.json` | `POST dashboard-api/change-role-assignment` `{ action: 'assign' \| 'unassign', … }`: assign or remove a role holder; returns the new assignments (Admin) |
| `Purchasing - Notify.json` | The `notify` sub-workflow: renders a templated email (`approval_needed`, `resubmitted`, `returned`, `declined`, `approved`, `ordered`) that links to the dashboard and sends it with Gmail |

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
function as the signed-in user's email — `submit_request`, `resubmit_request`, `record_decision`,
`transition_status`, `list_requests`, `get_request`, `form_options`, `reference_data`, `save_reference_data`,
`role_assignments`, `change_role_assignment` — and passes the result on. Who may see or approve a request, the
Request Number, the Approval Chain, and every status change are decided inside Postgres; no
workflow runs an `UPDATE` (a trigger refuses direct status updates anyway). The functions return
who to email (`notify: [{ email, name, reason }]`) and the workflow only sends it.

When the database refuses a call, its message is written for staff, so the webhook returns it as
`{ "error": "…" }`: **403** for "only the current approver" or "only the Requester", **404** for a
request the user can't see, **409** for a request in the wrong state (not waiting for approval,
not Returned, or a status move that isn't allowed from where it is, such as Approved → Received),
**422** for anything else (form checks, a missing reason or note).
Reference data and role changes, and status moves, refused for the wrong role are **403** too.

Emails go through **Purchasing - Notify**: it takes `template`, `to`, `toName` and the `request`
(as returned by `get_request`), and every email links to
`https://purchases.smaschool.org/dashboard/requests/<id>`. Emails never carry an action link.

| Template | To | When |
|----------|----|------|
| `approval_needed` | the approver whose step it is | Submitted, approved by the previous step, or resubmitted after a Department change restarted the chain |
| `resubmitted` | the approver who Returned it | The Requester resubmitted a Returned request |
| `returned` | the Requester | Returned; quotes the approver's note and links to the request, where the Requester edits and resubmits |
| `declined` | the Requester | Declined; quotes the reason |
| `approved` | the Requester | Fully approved (the last step of the Approval Chain approved it) |
| `ordered` | the Requester | Marked Ordered by Accounts Payable; quotes any note, and asks them to mark it Received when it arrives |

The reason or note is read from the request's timeline (`history`), where the database writes it
with the Decline or Return.

### No decisions by email

Approve, Return and Decline happen only on the dashboard, after signing in. No dashboard or Purchasing
workflow reads the mailbox: there is no Gmail trigger, no polling for replies, and no "reply DECLINE" path. Replying to
a notification does nothing. (The legacy `PO Workflow.json`, which still declines by a polled Gmail
reply, keeps serving the old form only until the cutover, #18, deactivates it.)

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
