# Database

The system of record is RDS Postgres 17 ([ADR-0002](../docs/adr/0002-rds-postgres-replaces-google-sheets.md)).
Status rules live here as Postgres functions ([ADR-0001](../docs/adr/0001-n8n-only-with-database-enforced-status-rules.md)),
so this folder holds both the schema and the tests that pin those rules down.

```
db/
├── migrations/      # dbmate SQL migrations — applied identically locally and to RDS
├── tests/           # pgTAP tests, one file per area, run by pg_prove
├── fixtures/        # hand-run SQL for manual smoke tests (never applied by dbmate)
├── Dockerfile       # postgres:17 + pgTAP + pg_prove
├── compose.yml      # throwaway db → migrate → tests
├── test.ps1/.sh     # the one command
└── migrate-rds.ps1  # apply migrations to RDS through an SSM tunnel
```

The only prerequisite for tests is Docker.

## Public interface

n8n calls only these functions; tables are internal and may change. Each takes the signed-in
staff member's email and decides for itself what that person may see or do.

| Function | What it does |
|----------|--------------|
| `roles_for(email)` | The roles a staff member holds (always includes `requester`) |
| `form_options()` | Active Accounts (with Department) and Vendors for the request form |
| `submit_request(email, name, request jsonb)` | Validates the form, assigns the next fiscal-year Request Number (`PR-FY27-0001`; the fiscal year starts July 1, school time), builds the Approval Chain from the role assignments, and returns `{ requestId, requestNumber, status, notify }` |
| `record_decision(email, request_id, 'approve' \| 'return' \| 'decline', note)` | As the current approver only: Approve moves to the next step (Department Approver → Principal) or to Approved; Return (note required) sends it back to the Requester; Decline (reason required) ends it. Returns `{ …, status, notify }`, where `notify` is the next approver, or the Requester when it is fully approved (`approved`), Returned or Declined |
| `transition_status(email, request_id, 'ordered' \| 'received' \| 'closed', note?)` | The single gate for status moves after approval, listed in the `status_move` table. For a Direct Purchase: Approved → Ordered (Accounts Payable only), Ordered → Received (the Requester or Accounts Payable), Received → Closed (Accounts Payable only). Any other move is refused with `55000`, the wrong person with `42501`. Returns `{ …, status, notify }`, where `notify` is the Requester when it is marked Ordered |
| `resubmit_request(email, request_id, request jsonb)` | As the Requester only, for a Returned request: saves the edited form (checked like a new one) and resumes the Approval Chain at the approver who Returned it, keeping earlier approvals; if the Accounts now belong to another Department, rebuilds the chain for that Department and starts again. Returns `{ …, status, chainRestarted, notify }` |
| `list_requests(email, 'mine' \| 'awaiting_me' \| 'department' \| 'all' \| 'to_order' \| 'awaiting_receipt')` | The user's own requests, those waiting on them, every request (past and present) for the Departments they are Department Approver for, every request (`all`: Principal, Accounts Payable and Admin only), approved Direct Purchases to buy (`to_order`), or Ordered requests not yet Received (`awaiting_receipt`). The last two are Accounts Payable only and list the longest-waiting first. Each row has `status_changed_at`, when it reached its current status |
| `get_request(email, request_id)` | One request with Line Items, Vendor, Approval Chain and history (with Return notes and Decline reasons), `canApprove`, `canResubmit` and `statusMoves` (the statuses the user may move it to now, e.g. `["ordered"]`), or `NULL` if the user may not see it |
| `reference_data(email)` | Every Department, Account and Vendor, inactive ones included (Accounts Payable only) |
| `save_reference_data(email, kind, record jsonb)` | Adds (no id) or edits a `department`, `account` or `vendor`; keys left out keep their value. Nothing is deleted: `active: false` takes it off the form and past requests keep it. Deactivating a Department deactivates its Accounts; an Account already on a request can't change code or Department (Accounts Payable only) |
| `role_assignments(email)` | Every role assignment and Department (Admin only) |
| `change_role_assignment(email, change jsonb)` | `{ action: 'assign', email, role, departmentId? }` or `{ action: 'unassign', roleAssignmentId }`. The Principal and each Department's Department Approver have one holder, so assigning replaces them; Accounts Payable and Admin may have several. The Principal and the last Admin can't be removed. New Approval Chains use the new holders; chains already built keep theirs (Admin only) |

Status changes happen only inside these functions, through `set_request_status()`, which also
writes the audit log in the same transaction. A trigger refuses any other `UPDATE` of a request's
status, and the audit log refuses `UPDATE` and `DELETE` (ADR-0001). Changes to Accounts,
Departments, Vendors and role assignments are written, with who made them and the record before
and after, to `admin_audit_log`, which is append-only too. Errors use SQLSTATE `22023`
for form checks, `42501` for permission, `P0002` for a request the user can't see and `55000`
for a request in the wrong state; their messages are written to be shown to staff.

## Run the tests

```powershell
./db/test.ps1
```

(`./db/test.sh` on macOS/Linux.) This builds the image, starts a throwaway Postgres
in tmpfs, applies every migration in `migrations/`, runs every `.sql` file under `tests/`
with `pg_prove`, and tears everything down. The exit code is the suite's.

## Write a migration

Migrations are plain SQL run by [dbmate](https://github.com/amacneil/dbmate). Name files
`YYYYMMDDHHMMSS_what_it_does.sql`, with an up and a down section:

```sql
-- migrate:up
CREATE TABLE department (...);

-- migrate:down
DROP TABLE department;
```

Never edit a migration that has been applied to RDS; add a new one.

## Write a test

Each test file runs in its own transaction and rolls back, and creates pgTAP inside
that transaction so the extension never lands in a real database:

```sql
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
SELECT plan(1);
SELECT ok(true, 'describe the behaviour');
SELECT * FROM finish();
ROLLBACK;
```

See the [pgTAP docs](https://pgtap.org/documentation.html) for assertions such as
`throws_ok`, `results_eq` and `has_function`.

## Apply migrations to RDS

RDS accepts connections only from the n8n instance, so the script tunnels through it
with SSM and reads the credentials from Secrets Manager (`st-marys-po/rds/master`).
You need the AWS CLI v2, the Session Manager plugin, Docker, and AWS credentials.

```powershell
./db/migrate-rds.ps1               # status: which migrations are applied / pending
```

```powershell
./db/migrate-rds.ps1 -Action up    # apply pending migrations
```

Run the test suite first; migrations that pass locally run unchanged on RDS.

To run a one-off SQL file (such as a smoke-test fixture) through the same tunnel:

```powershell
./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-direct-purchase.sql
```

## Connect n8n

n8n reaches RDS directly from its instance. One-time setup after `terraform apply`:

1. Read the credentials (prints the secret JSON — don't paste it anywhere else):
   ```powershell
   aws secretsmanager get-secret-value --secret-id st-marys-po/rds/master --query SecretString --output text
   ```
2. In n8n, **Credentials → Add credential → Postgres**, named `Purchasing DB`:
   - Host, Database, User, Password, Port: from the secret (`host`, `dbname`, `username`, `password`, `port`)
   - SSL: **Require** (RDS enforces TLS)
   - Ignore SSL Issues: **on**, unless you load the [RDS CA bundle](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html)
3. Click **Test** — it should report "Connection tested successfully".

The password lives only in Secrets Manager and the (encrypted) Terraform state. It is
not rotated automatically, because n8n holds a copy; if you rotate it, update the n8n
credential too.

## Backups and restore

Automated daily backups are kept for 7 days, which also enables point-in-time restore
to any second in that window (RDS console → the instance → **Actions → Restore to point
in time**; this creates a new instance). Deletion protection is on, and a final snapshot
is taken if the instance is ever deleted.
