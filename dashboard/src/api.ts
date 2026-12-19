import { config } from './config';

export type Role = 'requester' | 'principal' | 'department_approver' | 'accounts_payable' | 'admin';

export interface RoleAssignment {
  role: Role;
  departmentId: number | null;
  departmentName: string | null;
}

export interface Me {
  user: { email: string; name: string; picture: string | null };
  roles: RoleAssignment[];
}

/**
 * Which list: the user's own, their approval queue, their Department's (Department Approvers),
 * every request (the Principal, Accounts Payable and the Admin), or Accounts Payable's action
 * views: approved Direct Purchases to buy, and Ordered requests not yet Received (both oldest first).
 */
export type ListScope = 'mine' | 'awaiting-me' | 'department' | 'all' | 'to-order' | 'awaiting-receipt';

export type RequestType = 'po_request' | 'direct_purchase' | 'reimbursement';

export type RequestStatus =
  | 'awaiting_department_approver'
  | 'awaiting_principal'
  | 'returned'
  | 'approved'
  | 'awaiting_vendor_verification'
  | 'ordered'
  | 'reimbursed'
  | 'received'
  | 'closed'
  | 'declined'
  | 'cancelled';

/** A status move after approval, made with transition_status. */
export type StatusMove = 'ordered' | 'received' | 'closed';

export interface Account {
  accountId: number;
  code: string;
  name: string | null;
  departmentId: number;
  department: string;
}

export interface Vendor {
  vendorId: number;
  name: string;
  address: string | null;
  cityStateZip: string | null;
  phone: string | null;
  webAddress: string | null;
  contactName: string | null;
  contactEmail: string | null;
}

export interface FormOptions {
  accounts: Account[];
  vendors: Vendor[];
}

export interface RequestSummary {
  request_id: number;
  request_number: string;
  request_type: RequestType;
  status: RequestStatus;
  purpose: string;
  department: string;
  vendor: string;
  requester_email: string;
  requester_name: string | null;
  total: number;
  submitted_at: string;
  /** When the request reached its current status. */
  status_changed_at: string | null;
}

export interface LineItem {
  position: number;
  accountId: number;
  accountCode: string;
  accountName: string | null;
  quantity: number;
  itemNumber: string | null;
  description: string;
  unitPrice: number;
  link: string | null;
  lineTotal: number;
}

export interface ApprovalStep {
  step: number;
  role: 'department_approver' | 'principal';
  approverEmail: string;
  approverName: string | null;
  decision: 'approved' | 'returned' | 'declined' | null;
  decidedAt: string | null;
  current: boolean;
}

export interface HistoryEntry {
  at: string;
  actorEmail: string;
  actorName: string | null;
  action: string;
  fromStatus: RequestStatus | null;
  toStatus: RequestStatus | null;
  note: string | null;
}

export interface PurchaseRequest {
  requestId: number;
  requestNumber: string;
  requestType: RequestType;
  status: RequestStatus;
  purpose: string;
  dateNeeded: string | null;
  submittedAt: string;
  requester: { email: string; name: string | null };
  department: string;
  departmentId: number;
  vendor: Vendor;
  lineItems: LineItem[];
  subtotal: number;
  shipping: number;
  tax: number;
  total: number;
  approvalChain: ApprovalStep[];
  history: HistoryEntry[];
  /** The signed-in user is the current approver: they may Approve, Return or Decline. */
  canApprove: boolean;
  /** The signed-in user is the Requester and the request is Returned. */
  canResubmit: boolean;
  /** The status moves the signed-in user may make now, e.g. ['ordered'] for Accounts Payable. */
  statusMoves: StatusMove[];
}

export interface NewLineItem {
  accountId: number;
  quantity: number;
  itemNumber: string;
  description: string;
  unitPrice: number;
  link: string;
}

export interface NewRequest {
  requestType: RequestType;
  purpose: string;
  dateNeeded: string;
  vendorId: number;
  shipping: number;
  tax: number;
  lineItems: NewLineItem[];
}

/** An approver's decision. Return needs a note for the Requester; Decline needs a reason. */
export type Decision = 'approve' | 'return' | 'decline';

export interface Submitted {
  requestId: number;
  requestNumber: string;
  status: RequestStatus;
}

// ── Reference data (Accounts Payable) ─────────────────────────────────────────
export interface DepartmentRecord {
  departmentId: number;
  name: string;
  active: boolean;
}

export interface AccountRecord {
  accountId: number;
  code: string;
  name: string | null;
  departmentId: number;
  department: string;
  active: boolean;
  /** Already on a Purchase Request: its code and Department can't change. */
  used: boolean;
}

export interface VendorRecord extends Vendor {
  verified: boolean;
  active: boolean;
}

export interface ReferenceData {
  departments: DepartmentRecord[];
  accounts: AccountRecord[];
  vendors: VendorRecord[];
}

export type ReferenceKind = 'department' | 'account' | 'vendor';

// ── Role assignments (Admin) ─────────────────────────────────────────────────
export type AssignableRole = Exclude<Role, 'requester'>;

export interface RoleHolder {
  roleAssignmentId: number;
  role: AssignableRole;
  departmentId: number | null;
  departmentName: string | null;
  email: string;
  name: string | null;
}

export interface RoleAssignments {
  assignments: RoleHolder[];
  departments: DepartmentRecord[];
}

export type RoleChange =
  | { action: 'assign'; email: string; role: AssignableRole; departmentId?: number }
  | { action: 'unassign'; roleAssignmentId: number };

export class UnauthorizedError extends Error {}
export class NotFoundError extends Error {}

// Every dashboard-api call carries the Google ID token; n8n verifies it.
async function call<T>(path: string, idToken: string, body?: unknown): Promise<T> {
  const res = await fetch(`${config.apiBaseUrl}/${path}`, {
    method: body === undefined ? 'GET' : 'POST',
    headers: {
      Authorization: `Bearer ${idToken}`,
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (res.status === 401) throw new UnauthorizedError('Your sign-in was not accepted.');
  if (!res.ok) {
    // The database's messages are written for staff, so show them as they are.
    const message = await res
      .json()
      .then((b: { error?: string }) => b.error)
      .catch(() => undefined);
    const err = message ?? `The server returned ${res.status}.`;
    throw res.status === 404 ? new NotFoundError(err) : new Error(err);
  }
  return res.json() as Promise<T>;
}

export const getMe = (idToken: string) => call<Me>('me', idToken);

/** The dashboard API, bound to the signed-in user's ID token. */
export function apiFor(idToken: string) {
  return {
    formOptions: () => call<FormOptions>('form-options', idToken),
    listRequests: (scope: ListScope) =>
      call<{ requests: RequestSummary[] }>(`requests?scope=${scope}`, idToken).then((r) => r.requests),
    getRequest: (id: number) => call<PurchaseRequest>(`request?id=${encodeURIComponent(id)}`, idToken),
    submitRequest: (request: NewRequest) => call<Submitted>('submit-request', idToken, request),
    decide: (requestId: number, decision: Decision, note = '') =>
      call<Submitted>('record-decision', idToken, { requestId, decision, note }),
    /** Resubmit a Returned request with the edited form. */
    resubmitRequest: (requestId: number, request: NewRequest) =>
      call<Submitted & { chainRestarted: boolean }>('resubmit-request', idToken, { ...request, requestId }),
    /** Mark a request Ordered, Received or Closed, with an optional note. */
    updateStatus: (requestId: number, status: StatusMove, note = '') =>
      call<Submitted>('update-status', idToken, { requestId, status, note }),
    referenceData: () => call<ReferenceData>('reference-data', idToken),
    /** Add (no id in the record) or edit a Department, Account or Vendor; returns it as saved. */
    saveReferenceData: <T,>(kind: ReferenceKind, record: Record<string, unknown>) =>
      call<T>('save-reference-data', idToken, { kind, record }),
    roleAssignments: () => call<RoleAssignments>('role-assignments', idToken),
    changeRoleAssignment: (change: RoleChange) => call<RoleAssignments>('change-role-assignment', idToken, change),
  };
}

export type Api = ReturnType<typeof apiFor>;
