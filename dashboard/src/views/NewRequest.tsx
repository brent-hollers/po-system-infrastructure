import { useMemo, useState } from 'react';
import { UnauthorizedError, type Account, type Api, type FormOptions, type RequestType, type Vendor } from '../api';
import { money } from '../format';
import { linkProps, navigate } from '../router';
import { useLoad } from '../useLoad';

interface Props {
  api: Api;
  onUnauthorized: () => void;
}

// Each Request Type explains itself (spec #1, story 3). Only Direct Purchase is
// open so far; PO Requests (#10) and Reimbursements (#9) follow.
const TYPES: { value: RequestType; label: string; help: string; available: boolean }[] = [
  {
    value: 'direct_purchase',
    label: 'Direct Purchase',
    help: 'Accounts Payable buys it on the school card. No Purchase Order is needed.',
    available: true,
  },
  {
    value: 'po_request',
    label: 'PO Request',
    help: 'You have a quote or invoice and the Vendor needs a Purchase Order.',
    available: false,
  },
  {
    value: 'reimbursement',
    label: 'Reimbursement',
    help: 'You already paid with your own money and need to be paid back. Requires a receipt.',
    available: false,
  },
];

interface LineDraft {
  key: number;
  accountId: string;
  quantity: string;
  itemNumber: string;
  description: string;
  unitPrice: string;
  link: string;
}

let nextKey = 1;
// A new Line Item starts on the previous one's Account: most requests charge one.
const blankLine = (accountId = ''): LineDraft => ({
  key: nextKey++,
  accountId,
  quantity: '1',
  itemNumber: '',
  description: '',
  unitPrice: '',
  link: '',
});

const num = (s: string) => (s.trim() === '' ? 0 : Number(s));

export function NewRequest({ api, onUnauthorized }: Props) {
  const [options] = useLoad(() => api.formOptions(), onUnauthorized, [api]);

  return (
    <section className="card">
      <h1>New Purchase Request</h1>
      {options.kind === 'loading' && <p className="muted">Loading the form…</p>}
      {options.kind === 'error' && <p className="error">{options.error.message}</p>}
      {options.kind === 'ready' && <RequestForm api={api} onUnauthorized={onUnauthorized} options={options.data} />}
    </section>
  );
}

function RequestForm({ api, onUnauthorized, options }: Props & { options: FormOptions }) {
  const [requestType, setRequestType] = useState<RequestType>('direct_purchase');
  const [vendorId, setVendorId] = useState('');
  const [purpose, setPurpose] = useState('');
  const [dateNeeded, setDateNeeded] = useState('');
  const [lines, setLines] = useState<LineDraft[]>([blankLine()]);
  const [shipping, setShipping] = useState('');
  const [tax, setTax] = useState('');
  const [error, setError] = useState<string>();
  const [submitting, setSubmitting] = useState(false);

  const vendor: Vendor | undefined = options.vendors.find((v) => String(v.vendorId) === vendorId);
  const subtotal = useMemo(() => lines.reduce((sum, l) => sum + num(l.quantity) * num(l.unitPrice), 0), [lines]);
  const total = subtotal + num(shipping) + num(tax);

  const accountsByDepartment = useMemo(() => {
    const groups = new Map<string, FormOptions['accounts']>();
    for (const a of options.accounts) groups.set(a.department, [...(groups.get(a.department) ?? []), a]);
    return [...groups.entries()];
  }, [options.accounts]);

  // A Split Request may charge several Accounts, but only of one Department. The
  // database enforces this; the form says so before the Requester submits.
  const chosen = useMemo(() => {
    const accounts = lines
      .map((l) => options.accounts.find((a) => String(a.accountId) === l.accountId))
      .filter((a): a is Account => a !== undefined);
    return {
      departments: [...new Set(accounts.map((a) => a.department))].sort(),
      accountCount: new Set(accounts.map((a) => a.accountId)).size,
    };
  }, [lines, options.accounts]);
  const spansDepartments = chosen.departments.length > 1;

  const updateLine = (key: number, patch: Partial<LineDraft>) =>
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...patch } : l)));

  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError(undefined);
    setSubmitting(true);
    try {
      // The database checks every rule again; these fields only shape the request.
      const submitted = await api.submitRequest({
        requestType,
        purpose,
        dateNeeded,
        vendorId: Number(vendorId),
        shipping: num(shipping),
        tax: num(tax),
        lineItems: lines.map((l) => ({
          accountId: Number(l.accountId),
          quantity: num(l.quantity),
          itemNumber: l.itemNumber,
          description: l.description,
          unitPrice: num(l.unitPrice),
          link: l.link,
        })),
      });
      navigate({ page: 'request', id: submitted.requestId });
    } catch (err) {
      if (err instanceof UnauthorizedError) return onUnauthorized();
      setError((err as Error).message);
      setSubmitting(false);
    }
  };

  return (
    <form onSubmit={submit} className="form">
      <fieldset>
        <legend>Request Type</legend>
        <div className="types">
          {TYPES.map((t) => (
            <label key={t.value} className={`type ${t.available ? '' : 'disabled'}`}>
              <input
                type="radio"
                name="requestType"
                value={t.value}
                checked={requestType === t.value}
                disabled={!t.available}
                onChange={() => setRequestType(t.value)}
              />
              <span>
                <strong>{t.label}</strong>
                {!t.available && <em className="muted"> — coming soon</em>}
                <span className="muted small block">{t.help}</span>
              </span>
            </label>
          ))}
        </div>
      </fieldset>

      <div className="grid">
        <label>
          <span>Vendor <span className="req">*</span></span>
          <select value={vendorId} onChange={(e) => setVendorId(e.target.value)} required>
            <option value="">— choose a Vendor —</option>
            {options.vendors.map((v) => (
              <option key={v.vendorId} value={v.vendorId}>
                {v.name}
              </option>
            ))}
          </select>
        </label>
      </div>
      {options.accounts.length === 0 && (
        <p className="error small">No Accounts are set up yet. Ask Accounts Payable to add them.</p>
      )}
      {vendor && <VendorDetails vendor={vendor} />}

      <div className="grid">
        <label className="wide">
          <span>Purpose <span className="req">*</span></span>
          <input value={purpose} onChange={(e) => setPurpose(e.target.value)} required placeholder="What is this for?" />
        </label>
        <label>
          Date needed
          <input type="date" value={dateNeeded} onChange={(e) => setDateNeeded(e.target.value)} />
        </label>
      </div>

      <fieldset>
        <legend>Line Items</legend>
        {lines.map((l, i) => (
          <div key={l.key} className="line">
            <label className="qty">
              Qty
              <input type="number" min="0.001" step="any" value={l.quantity} required
                onChange={(e) => updateLine(l.key, { quantity: e.target.value })} />
            </label>
            <label>
              Item number
              <input value={l.itemNumber} onChange={(e) => updateLine(l.key, { itemNumber: e.target.value })} />
            </label>
            <label className="wide">
              <span>Description <span className="req">*</span></span>
              <input value={l.description} required onChange={(e) => updateLine(l.key, { description: e.target.value })} />
            </label>
            <label className="price">
              <span>Unit price <span className="req">*</span></span>
              <input type="number" min="0" step="0.01" value={l.unitPrice} required
                onChange={(e) => updateLine(l.key, { unitPrice: e.target.value })} />
            </label>
            <label className="wide">
              <span>Account <span className="req">*</span></span>
              <select value={l.accountId} required onChange={(e) => updateLine(l.key, { accountId: e.target.value })}>
                <option value="">— choose an Account —</option>
                {accountsByDepartment.map(([department, accounts]) => (
                  <optgroup key={department} label={department}>
                    {accounts.map((a) => (
                      <option key={a.accountId} value={a.accountId}>
                        {a.code}
                        {a.name ? ` — ${a.name}` : ''}
                      </option>
                    ))}
                  </optgroup>
                ))}
              </select>
            </label>
            <label className="wide">
              Link
              <input type="url" value={l.link} placeholder="https://" onChange={(e) => updateLine(l.key, { link: e.target.value })} />
            </label>
            <div className="line-foot">
              <span className="muted">Line {i + 1}: {money(num(l.quantity) * num(l.unitPrice))}</span>
              {lines.length > 1 && (
                <button type="button" className="text" onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))}>
                  Remove
                </button>
              )}
            </div>
          </div>
        ))}
        <button type="button" className="secondary"
          onClick={() => setLines((ls) => [...ls, blankLine(ls[ls.length - 1]?.accountId)])}>
          Add Line Item
        </button>
        {spansDepartments ? (
          <p className="error small" role="alert">
            These Accounts belong to different Departments ({chosen.departments.join(', ')}). A request can
            only charge one Department's Accounts: submit one request per Department.
          </p>
        ) : (
          chosen.departments.length === 1 && (
            <p className="muted small">
              Department: {chosen.departments[0]}
              {chosen.accountCount > 1 && ` · split across ${chosen.accountCount} Accounts`}
            </p>
          )
        )}
      </fieldset>

      <div className="grid totals">
        <label>
          Shipping
          <input type="number" min="0" step="0.01" value={shipping} onChange={(e) => setShipping(e.target.value)} />
        </label>
        <label>
          Tax
          <input type="number" min="0" step="0.01" value={tax} onChange={(e) => setTax(e.target.value)} />
        </label>
        <div className="total">
          <span className="muted">Total</span>
          <strong>{money(total)}</strong>
        </div>
      </div>

      {error && <p className="error">{error}</p>}
      <div className="actions">
        <a className="text" {...linkProps({ page: 'my-requests' })}>
          Cancel
        </a>
        <button type="submit" disabled={submitting || spansDepartments}>
          {submitting ? 'Submitting…' : 'Submit request'}
        </button>
      </div>
    </form>
  );
}

function VendorDetails({ vendor: v }: { vendor: Vendor }) {
  const lines = [
    [v.address, v.cityStateZip].filter(Boolean).join(', '),
    v.phone,
    v.webAddress,
    [v.contactName, v.contactEmail].filter(Boolean).join(' · '),
  ].filter(Boolean);
  if (lines.length === 0) return null;
  return (
    <div className="vendor muted small">
      {lines.map((l) => (
        <div key={l}>{l}</div>
      ))}
    </div>
  );
}
