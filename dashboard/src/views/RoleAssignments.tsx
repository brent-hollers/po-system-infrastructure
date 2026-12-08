import { useState } from 'react';
import {
  UnauthorizedError,
  type Api,
  type AssignableRole,
  type DepartmentRecord,
  type RoleAssignments as Data,
  type RoleChange,
  type RoleHolder,
} from '../api';
import { config } from '../config';
import { useLoad } from '../useLoad';

interface Props {
  api: Api;
  onUnauthorized: () => void;
}

type Change = (change: RoleChange) => Promise<void>;

/**
 * The Admin's screen for who holds each role. The Principal and each Department's
 * Department Approver have one holder, so assigning replaces them; Accounts
 * Payable and Admin may have several. The database enforces every rule.
 */
export function RoleAssignments({ api, onUnauthorized }: Props) {
  const [state, reload] = useLoad(() => api.roleAssignments(), onUnauthorized, [api]);
  const [data, setData] = useState<Data>();
  const current = data ?? (state.kind === 'ready' ? state.data : undefined);

  const change: Change = async (c) => {
    try {
      setData(await api.changeRoleAssignment(c));
    } catch (err) {
      if (err instanceof UnauthorizedError) onUnauthorized();
      throw err;
    }
  };

  return (
    <section className="card">
      <h1>Roles</h1>
      <p className="muted">
        New Purchase Requests follow these assignments. Requests already waiting on someone stay with them.
      </p>
      {state.kind === 'loading' && <p className="muted">Loading…</p>}
      {state.kind === 'error' && (
        <p className="error">
          {state.error.message}{' '}
          <button className="text" onClick={reload}>
            Try again
          </button>
        </p>
      )}
      {current && <Roles data={current} change={change} />}
    </section>
  );
}

function Roles({ data, change }: { data: Data; change: Change }) {
  const holders = (role: AssignableRole, departmentId: number | null = null) =>
    data.assignments.filter((a) => a.role === role && a.departmentId === departmentId);
  // Active Departments, plus any inactive one that still has a Department Approver to remove.
  const departments = data.departments.filter(
    (d) => d.active || holders('department_approver', d.departmentId).length > 0,
  );
  const admins = holders('admin');

  return (
    <>
      <h2>Principal</h2>
      <p className="muted small">The final approver of every request, and the only approver where a Department has no Department Approver.</p>
      <Slot label="Principal" role="principal" holders={holders('principal')} single change={change} removable={false} />

      <h2>Department Approvers</h2>
      <p className="muted small">Approves a Department's requests before the Principal. Leave empty for a Principal-only Department.</p>
      {departments.map((d) => (
        <DepartmentSlot key={d.departmentId} department={d} holders={holders('department_approver', d.departmentId)} change={change} />
      ))}
      {departments.length === 0 && <p className="muted">No Departments yet. Accounts Payable adds them.</p>}

      <h2>Accounts Payable</h2>
      <Slot label="Accounts Payable" role="accounts_payable" holders={holders('accounts_payable')} change={change} />

      <h2>Admin</h2>
      <Slot label="Admin" role="admin" holders={admins} change={change} removable={admins.length > 1} />
    </>
  );
}

function DepartmentSlot({ department, holders, change }: { department: DepartmentRecord; holders: RoleHolder[]; change: Change }) {
  return (
    <div className="slot-group">
      <div className="slot-title">
        {department.name}
        {!department.active && <span className="badge">Inactive</span>}
      </div>
      <Slot
        label={`${department.name} Department Approver`}
        role="department_approver"
        departmentId={department.departmentId}
        holders={holders}
        single
        canAssign={department.active}
        change={change}
      />
    </div>
  );
}

const who = (h: RoleHolder) => (h.name ? `${h.name} (${h.email})` : h.email);

function Slot({
  label,
  role,
  departmentId,
  holders,
  single = false,
  removable = true,
  canAssign = true,
  change,
}: {
  label: string;
  role: AssignableRole;
  departmentId?: number;
  holders: RoleHolder[];
  single?: boolean;
  removable?: boolean;
  canAssign?: boolean;
  change: Change;
}) {
  const [adding, setAdding] = useState(false);
  const [email, setEmail] = useState('');
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);

  const run = async (c: RoleChange) => {
    setError(undefined);
    setBusy(true);
    try {
      await change(c);
      setAdding(false);
      setEmail('');
    } catch (err) {
      setError((err as Error).message);
    } finally {
      setBusy(false);
    }
  };

  const assign = (e: React.FormEvent) => {
    e.preventDefault();
    const address = email.trim().toLowerCase();
    const replacing = single ? holders[0] : undefined;
    if (
      replacing &&
      !window.confirm(
        `Replace ${who(replacing)} as ${label} with ${address}?\n\n` +
          `New requests will go to ${address}. Requests already waiting on ${replacing.email} stay with them.`,
      )
    )
      return;
    void run({ action: 'assign', email: address, role, ...(departmentId ? { departmentId } : {}) });
  };

  const remove = (h: RoleHolder) => {
    if (!window.confirm(`Remove ${who(h)} as ${label}?`)) return;
    void run({ action: 'unassign', roleAssignmentId: h.roleAssignmentId });
  };

  const verb = single ? (holders.length ? 'Replace' : 'Assign') : 'Add';

  return (
    <div className="slot">
      <ul className="holders">
        {holders.length === 0 && <li className="muted">Nobody assigned</li>}
        {holders.map((h) => (
          <li key={h.roleAssignmentId}>
            <span>{who(h)}</span>
            {removable && (
              <button className="text" onClick={() => remove(h)} disabled={busy}>
                Remove
              </button>
            )}
          </li>
        ))}
      </ul>
      {canAssign && !adding && (
        <button className="secondary small-button" onClick={() => setAdding(true)} disabled={busy}>
          {verb}…
        </button>
      )}
      {adding && (
        <form className="assign" onSubmit={assign}>
          <input
            type="email"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
            placeholder={`name@${config.schoolDomain}`}
            required
            autoFocus
            aria-label={`${label} email`}
          />
          <button type="submit" disabled={busy}>
            {busy ? 'Saving…' : verb}
          </button>
          <button type="button" className="secondary" onClick={() => setAdding(false)} disabled={busy}>
            Cancel
          </button>
        </form>
      )}
      {error && <p className="error small">{error}</p>}
    </div>
  );
}
