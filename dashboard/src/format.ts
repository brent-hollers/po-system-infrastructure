import type { RequestStatus, RequestType } from './api';

// Display names follow CONTEXT.md.
export const REQUEST_TYPES: Record<RequestType, string> = {
  po_request: 'PO Request',
  direct_purchase: 'Direct Purchase',
  reimbursement: 'Reimbursement',
};

export const STATUSES: Record<RequestStatus, string> = {
  awaiting_department_approver: 'Awaiting Department Approver',
  awaiting_principal: 'Awaiting Principal',
  returned: 'Returned',
  approved: 'Approved',
  awaiting_vendor_verification: 'Awaiting Vendor Verification',
  ordered: 'Ordered',
  reimbursed: 'Reimbursed',
  received: 'Received',
  closed: 'Closed',
  declined: 'Declined',
  cancelled: 'Cancelled',
};

export const APPROVER_ROLES = { department_approver: 'Department Approver', principal: 'Principal' } as const;

const usd = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' });
export const money = (n: number | string) => usd.format(Number(n) || 0);

export const dateTime = (iso: string) =>
  new Date(iso).toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' });

export const date = (isoDate: string) =>
  new Date(`${isoDate}T12:00:00`).toLocaleDateString('en-US', { dateStyle: 'medium' });

export function statusClass(s: RequestStatus) {
  if (s === 'declined' || s === 'cancelled') return 'status bad';
  if (s.startsWith('awaiting') || s === 'returned') return 'status waiting';
  return 'status good';
}
