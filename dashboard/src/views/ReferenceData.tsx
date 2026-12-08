import { useState } from 'react';
import {
  UnauthorizedError,
  type AccountRecord,
  type Api,
  type DepartmentRecord,
  type ReferenceData as Data,
  type ReferenceKind,
  type VendorRecord,
} from '../api';
import { useLoad } from '../useLoad';

interface Props {
  api: Api;
  onUnauthorized: () => void;
}

/**
 * Accounts Payable's screen for the lists every request depends on. Nothing is
 * deleted: deactivating takes a record off the request form, and past requests
 * keep showing it. The database enforces every rule; this only shapes the input.
 */
export function ReferenceData({ api, onUnauthorized }: Props) {
  const [state, reload] = useLoad(() => api.referenceData(), onUnauthorized, [api]);
  const [kind, setKind] = useState<ReferenceKind>('account');
  const [showInactive, setShowInactive] = useState(false);

  return (
    <section className="card">
      <div className="card-head">
        <h1>Accounts, Departments &amp; Vendors</h1>
        <label className="check">
          <input type="checkbox" checked={showInactive} onChange={(e) => setShowInactive(e.target.checked)} />
          Show inactive
        </label>
      </div>
      <div className="segmented" role="tablist">
        {(
          [
            ['account', 'Accounts'],
            ['department', 'Departments'],
            ['vendor', 'Vendors'],
          ] as const
        ).map(([k, label]) => (
          <button key={k} role="tab" aria-selected={kind === k} className={kind === k ? 'on' : ''} onClick={() => setKind(k)}>
            {label}
          </button>
        ))}
      </div>

      {state.kind === 'loading' && <p className="muted">Loading…</p>}
      {state.kind === 'error' && (
        <p className="error">
          {state.error.message}{' '}
          <button className="text" onClick={reload}>
            Try again
          </button>
        </p>
      )}
      {state.kind === 'ready' && (
        <Records
          key={kind}
          kind={kind}
          data={state.data}
          showInactive={showInactive}
          save={async (record) => {
            try {
              await api.saveReferenceData(kind, record);
              reload();
            } catch (err) {
              if (err instanceof UnauthorizedError) onUnauthorized();
              throw err;
            }
          }}
        />
      )}
    </section>
  );
}

type Draft = Record<string, string | boolean>;
type Save = (record: Record<string, unknown>) => Promise<void>;

interface Field {
  key: string;
  label: string;
  required?: boolean;
  wide?: boolean;
}

const VENDOR_FIELDS: Field[] = [
  { key: 'name', label: 'Name', required: true, wide: true },
  { key: 'address', label: 'Address', wide: true },
  { key: 'cityStateZip', label: 'City, State ZIP' },
  { key: 'phone', label: 'Phone' },
  { key: 'webAddress', label: 'Website' },
  { key: 'contactName', label: 'Contact name' },
  { key: 'contactEmail', label: 'Contact email' },
];

function Records({ kind, data, showInactive, save }: { kind: ReferenceKind; data: Data; showInactive: boolean; save: Save }) {
  // null: no form open; 'new': adding; otherwise the id being edited.
  const [editing, setEditing] = useState<number | 'new' | null>(null);
  const close = () => setEditing(null);
  const saveAndClose: Save = async (record) => {
    await save(record);
    close();
  };

  const rows =
    kind === 'account' ? data.accounts : kind === 'department' ? data.departments : data.vendors;
  const visible = (rows as { active: boolean }[]).filter((r) => showInactive || r.active);
  const hidden = rows.length - visible.length;
  const noun = { account: 'Account', department: 'Department', vendor: 'Vendor' }[kind];

  const form = (record?: AccountRecord | DepartmentRecord | VendorRecord) => {
    if (kind === 'account')
      return <AccountForm record={record as AccountRecord | undefined} departments={data.departments} save={saveAndClose} cancel={close} />;
    if (kind === 'department')
      return <DepartmentForm record={record as DepartmentRecord | undefined} save={saveAndClose} cancel={close} />;
    return <VendorForm record={record as VendorRecord | undefined} save={saveAndClose} cancel={close} />;
  };

  return (
    <>
      <div className="actions left">
        {editing !== 'new' && <button onClick={() => setEditing('new')}>Add {noun}</button>}
        {hidden > 0 && <span className="muted small">{hidden} inactive hidden</span>}
      </div>
      {editing === 'new' && form()}
      {visible.length === 0 && editing !== 'new' && <p className="muted">No {noun}s yet.</p>}
      <ul className="records">
        {visible.map((r) => {
          const id = idOf(kind, r);
          return (
            <li key={id} className={r.active ? '' : 'inactive'}>
              {editing === id ? (
                form(r as AccountRecord | DepartmentRecord | VendorRecord)
              ) : (
                <div className="record">
                  <div>
                    <Summary kind={kind} r={r} />
                    {!r.active && <span className="badge">Inactive</span>}
                  </div>
                  <button className="text" onClick={() => setEditing(id)}>
                    Edit
                  </button>
                </div>
              )}
            </li>
          );
        })}
      </ul>
    </>
  );
}

function idOf(kind: ReferenceKind, r: unknown): number {
  if (kind === 'account') return (r as AccountRecord).accountId;
  if (kind === 'department') return (r as DepartmentRecord).departmentId;
  return (r as VendorRecord).vendorId;
}

function Summary({ kind, r }: { kind: ReferenceKind; r: unknown }) {
  if (kind === 'account') {
    const a = r as AccountRecord;
    return (
      <>
        <strong>{a.code}</strong>
        {a.name && <> — {a.name}</>} <span className="muted small">· {a.department}</span>
      </>
    );
  }
  if (kind === 'department') return <strong>{(r as DepartmentRecord).name}</strong>;
  const v = r as VendorRecord;
  const details = [v.cityStateZip, v.phone, v.contactEmail].filter(Boolean).join(' · ');
  return (
    <>
      <strong>{v.name}</strong>
      {details && <span className="muted small"> · {details}</span>}
    </>
  );
}

/** Shared shell: holds the draft, saves it, shows the database's message on failure. */
function EditForm({
  initial,
  save,
  cancel,
  children,
}: {
  initial: Draft;
  save: (draft: Draft) => Promise<void>;
  cancel: () => void;
  children: (draft: Draft, set: (key: string, value: string | boolean) => void) => React.ReactNode;
}) {
  const [draft, setDraft] = useState<Draft>(initial);
  const [error, setError] = useState<string>();
  const [saving, setSaving] = useState(false);
  const set = (key: string, value: string | boolean) => setDraft((d) => ({ ...d, [key]: value }));

  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError(undefined);
    setSaving(true);
    try {
      await save(draft);
    } catch (err) {
      setError((err as Error).message);
      setSaving(false);
    }
  };

  return (
    <form className="form edit" onSubmit={submit}>
      {children(draft, set)}
      {error && <p className="error">{error}</p>}
      <div className="actions">
        <button type="button" className="secondary" onClick={cancel} disabled={saving}>
          Cancel
        </button>
        <button type="submit" disabled={saving}>
          {saving ? 'Saving…' : 'Save'}
        </button>
      </div>
    </form>
  );
}

function ActiveBox({ draft, set, help }: { draft: Draft; set: (k: string, v: boolean) => void; help: string }) {
  return (
    <label className="check">
      <input type="checkbox" checked={draft.active as boolean} onChange={(e) => set('active', e.target.checked)} />
      <span>
        Active <span className="muted small">— {help}</span>
      </span>
    </label>
  );
}

function DepartmentForm({ record, save, cancel }: { record?: DepartmentRecord; save: Save; cancel: () => void }) {
  return (
    <EditForm
      initial={{ name: record?.name ?? '', active: record?.active ?? true }}
      cancel={cancel}
      save={(d) => save({ departmentId: record?.departmentId, name: d.name, active: d.active })}
    >
      {(d, set) => (
        <>
          <label>
            <span>Name <span className="req">*</span></span>
            <input value={d.name as string} onChange={(e) => set('name', e.target.value)} required autoFocus />
          </label>
          <ActiveBox draft={d} set={set} help="deactivating a Department also deactivates its Accounts" />
          <p className="muted small">The Admin assigns each Department's Department Approver on the Roles page.</p>
        </>
      )}
    </EditForm>
  );
}

function AccountForm({
  record,
  departments,
  save,
  cancel,
}: {
  record?: AccountRecord;
  departments: DepartmentRecord[];
  save: Save;
  cancel: () => void;
}) {
  const locked = record?.used ?? false;
  const choices = departments.filter((d) => d.active || d.departmentId === record?.departmentId);
  return (
    <EditForm
      initial={{
        code: record?.code ?? '',
        name: record?.name ?? '',
        departmentId: record ? String(record.departmentId) : '',
        active: record?.active ?? true,
      }}
      cancel={cancel}
      save={(d) =>
        save({
          accountId: record?.accountId,
          code: d.code,
          name: d.name,
          departmentId: Number(d.departmentId),
          active: d.active,
        })
      }
    >
      {(d, set) => (
        <>
          <div className="grid">
            <label>
              <span>Account code <span className="req">*</span></span>
              <input value={d.code as string} onChange={(e) => set('code', e.target.value)} required disabled={locked} autoFocus />
            </label>
            <label>
              <span>Department <span className="req">*</span></span>
              <select value={d.departmentId as string} onChange={(e) => set('departmentId', e.target.value)} required disabled={locked}>
                <option value="">— choose a Department —</option>
                {choices.map((dep) => (
                  <option key={dep.departmentId} value={dep.departmentId}>
                    {dep.name}
                    {dep.active ? '' : ' (inactive)'}
                  </option>
                ))}
              </select>
            </label>
            <label className="wide">
              Name
              <input value={d.name as string} onChange={(e) => set('name', e.target.value)} placeholder="e.g. Fine Arts Supplies" />
            </label>
          </div>
          {locked && (
            <p className="muted small">
              This Account is on past requests, so its code and Department can't change. To replace it, deactivate it
              and add a new Account.
            </p>
          )}
          <ActiveBox draft={d} set={set} help="inactive Accounts are hidden from the request form but stay on past requests" />
        </>
      )}
    </EditForm>
  );
}

function VendorForm({ record, save, cancel }: { record?: VendorRecord; save: Save; cancel: () => void }) {
  const initial: Draft = { active: record?.active ?? true };
  for (const f of VENDOR_FIELDS) initial[f.key] = (record?.[f.key as keyof VendorRecord] as string | null) ?? '';
  return (
    <EditForm
      initial={initial}
      cancel={cancel}
      save={(d) => save({ vendorId: record?.vendorId, ...d })}
    >
      {(d, set) => (
        <>
          <div className="grid">
            {VENDOR_FIELDS.map((f, i) => (
              <label key={f.key} className={f.wide ? 'wide' : undefined}>
                <span>
                  {f.label} {f.required && <span className="req">*</span>}
                </span>
                <input
                  value={d[f.key] as string}
                  onChange={(e) => set(f.key, e.target.value)}
                  required={f.required}
                  autoFocus={i === 0}
                  type={f.key === 'contactEmail' ? 'email' : 'text'}
                />
              </label>
            ))}
          </div>
          <ActiveBox draft={d} set={set} help="inactive Vendors are hidden from the request form but stay on past requests" />
        </>
      )}
    </EditForm>
  );
}
