import type { RoleAssignment } from './api';

// Display names follow CONTEXT.md.
const LABELS: Record<RoleAssignment['role'], string> = {
  requester: 'Requester',
  principal: 'Principal',
  department_approver: 'Department Approver',
  accounts_payable: 'Accounts Payable',
  admin: 'Admin',
};

const ORDER: RoleAssignment['role'][] = ['principal', 'department_approver', 'accounts_payable', 'admin', 'requester'];

export function roleLabel(r: RoleAssignment): string {
  const base = LABELS[r.role] ?? r.role;
  return r.departmentName ? `${base} — ${r.departmentName}` : base;
}

export function sortRoles(roles: RoleAssignment[]): RoleAssignment[] {
  return [...roles].sort(
    (a, b) =>
      ORDER.indexOf(a.role) - ORDER.indexOf(b.role) ||
      (a.departmentName ?? '').localeCompare(b.departmentName ?? ''),
  );
}
