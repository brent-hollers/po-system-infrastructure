# St. Mary's Academy Purchasing

How staff ask to spend school money, how that spending is approved, and how Accounts Payable carries an approved request through to payment.

## Language

### Requests

**Purchase Request**:
A staff member's submission asking to spend money from one Department's Accounts. The central record everything else hangs off.
_Avoid_: PO (for the submission), order, requisition, transaction

**Request Number**:
The sequential identifier every Purchase Request receives on submission, restarting each fiscal year (e.g. `PR-FY27-0001`). Requests migrated from the old system keep their original `PO-YYYYMMDD-NNNN` identifier.
_Avoid_: PO number (for the submission)

**Requester**:
The staff member who submitted a Purchase Request.
_Avoid_: submitter, user, recipient

**Request Type**:
Exactly one of PO Request, Direct Purchase, or Reimbursement; chosen by the Requester and never combined.

**PO Request**:
A Request Type for when the Requester has a quote or invoice and the Vendor needs a Purchase Order.

**Direct Purchase**:
A Request Type for a purchase made on the school card, or otherwise needing no Purchase Order document.
_Avoid_: card purchase, no-PO order

**Reimbursement**:
A Request Type for when the Requester already paid with personal funds and is asking to be paid back; requires a receipt.
_Avoid_: personal funds request

**Line Item**:
One thing being bought on a Purchase Request, charged to a single Account.

**Split Request**:
A Purchase Request whose Line Items are charged to more than one Account. All of those Accounts must belong to the same Department.

### Money and organisation

**Department**:
A budget-owning unit of the school (e.g. Athletics, Fine Arts). Determines who approves a Purchase Request.

**Account**:
A budget line, identified by an account code, that belongs to exactly one Department.
_Avoid_: account code (as the name of the concept), budget

**Vendor**:
The company money is paid to or a Purchase Order is sent to.
_Avoid_: supplier, company

**Purchase Order**:
The PDF document issued to a Vendor once a PO Request is fully approved.
_Avoid_: PO (for the submission)

**PO Number**:
The sequential identifier of a Purchase Order, separate from the Request Number and restarting each fiscal year (e.g. `PO-FY27-0001`).

### People and approval

**Department Approver**:
The person who approves Purchase Requests for a specific Department before the Principal does: the Assistant Principal for Fine Arts, the Athletic Director for Athletics.

**Principal**:
The final approver of every Purchase Request, and the only approver for Departments without a Department Approver.

**Approval Chain**:
The ordered approvers a Purchase Request must pass: its Department Approver (if any), then the Principal.

**Accounts Payable**:
The person who places orders, cuts reimbursement checks, receives deliveries, and keeps every Purchase Request's status current.
_Avoid_: AP clerk, bookkeeper

**Decline**:
An approver's final rejection of a Purchase Request, always with a reason.
_Avoid_: deny, reject

**Return**:
An approver sending a Purchase Request back to the Requester for changes; on resubmission the Approval Chain resumes at the approver who returned it.
_Avoid_: send back, reject

**Cancel**:
Withdrawing a Purchase Request so it goes no further. Any Requester may Cancel before full approval; after approval only an Admin may Cancel, only for a Direct Purchase or Reimbursement, and only before it is Ordered or Reimbursed. An approved PO Request can't be Cancelled.
_Avoid_: delete, void (for the request)

**Admin**:
A person who manages role assignments and may Cancel any Purchase Request; with the Principal, sees every request.

### Lifecycle

**Ordered**:
The point at which the purchase has been placed with the Vendor: emailing the Purchase Order counts for a PO Request; Accounts Payable buying on the school card counts for a Direct Purchase.

**Reimbursed**:
The point at which Accounts Payable has cut the check for a Reimbursement.

**Received**:
The point at which the goods for a Purchase Request have arrived; confirmable by the Requester or by Accounts Payable.

**Closed**:
The point at which the money for a Purchase Request is fully settled: Vendor invoice paid, card statement reconciled, or reimbursement check issued.
_Avoid_: complete, done

**Unverified Vendor**:
A Vendor typed in by a Requester rather than picked from the list, awaiting Accounts Payable's confirmation. A Purchase Order is never issued to an Unverified Vendor.

**Vendor Merge**:
Accounts Payable resolving an Unverified Vendor into an existing Vendor: its Purchase Requests and Purchase Orders are reassigned, and its name is kept as an alias.
