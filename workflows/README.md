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

### Import (one time)

1. Import `Dashboard - Verify Sign-In.json` first, then `Dashboard API - Me.json`.
2. In **DB - Resolve Roles**, select the `Purchasing DB` Postgres credential (see [db/README.md](../db/README.md#connect-n8n)).
3. In **Verify Sign-In** (in the Me workflow), re-select **Dashboard - Verify Sign-In** from the
   list if n8n assigned the sub-workflow a new ID on import.
4. Activate **Dashboard API - Me**. (The sub-workflow doesn't need activating.)

## Approval Flow Summary

1. **Trigger** — Staff submits a PO request via the frontend form
2. **Department Head** — receives email with Approve / Reject links
3. **Principal** — receives email after DH approval; can approve or reject
4. **Finance** — receives email after Principal approval; final sign-off
5. **Completion** — approved PO is delivered to the configured destination (TBD)
6. **Rejection** — submitter is notified at any stage if rejected
