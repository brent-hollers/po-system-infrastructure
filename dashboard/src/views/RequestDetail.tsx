import { useState } from 'react';
import { NotFoundError, UnauthorizedError, type Api, type HistoryEntry, type PurchaseRequest } from '../api';
import { APPROVER_ROLES, date, dateTime, money, REQUEST_TYPES, STATUSES, statusClass } from '../format';
import { linkProps } from '../router';
import { useLoad } from '../useLoad';

interface Props {
  api: Api;
  onUnauthorized: () => void;
  id: number;
}

export function RequestDetail({ api, onUnauthorized, id }: Props) {
  const [state, reload] = useLoad(() => api.getRequest(id), onUnauthorized, [api, id]);

  if (state.kind === 'loading') return <p className="muted">Loading…</p>;
  if (state.kind === 'error')
    return (
      <section className="card">
        <h1>{state.error instanceof NotFoundError ? 'Request not found' : 'Something went wrong'}</h1>
        <p className="muted">
          {state.error instanceof NotFoundError
            ? "It doesn't exist, or you don't have access to it."
            : state.error.message}
        </p>
        <a {...linkProps({ page: 'my-requests' })}>Back to my requests</a>
      </section>
    );

  return <Detail api={api} onUnauthorized={onUnauthorized} r={state.data} onChanged={reload} />;
}

function Detail({ api, onUnauthorized, r, onChanged }: { r: PurchaseRequest; onChanged: () => void } & Omit<Props, 'id'>) {
  return (
    <>
      <section className="card">
        <div className="card-head">
          <div>
            <h1>{r.requestNumber}</h1>
            <p className="muted">
              {REQUEST_TYPES[r.requestType]} · submitted {dateTime(r.submittedAt)} by {r.requester.name || r.requester.email}
            </p>
          </div>
          <span className={statusClass(r.status)}>{STATUSES[r.status]}</span>
        </div>

        {r.canApprove && <ApproveBar api={api} onUnauthorized={onUnauthorized} r={r} onApproved={onChanged} />}

        <dl className="facts">
          <dt>Purpose</dt>
          <dd>{r.purpose}</dd>
          <dt>Department</dt>
          <dd>{r.department}</dd>
          <dt>Vendor</dt>
          <dd>
            {r.vendor.name}
            {r.vendor.contactEmail && <span className="muted"> · {r.vendor.contactEmail}</span>}
          </dd>
          <dt>Date needed</dt>
          <dd>{r.dateNeeded ? date(r.dateNeeded) : '—'}</dd>
          <dt>Approval Chain</dt>
          <dd>
            <ApprovalChain r={r} />
          </dd>
        </dl>

        <h2>Line Items</h2>
        <div className="table-wrap">
          <table className="items">
            <thead>
              <tr>
                <th>Qty</th>
                <th>Item</th>
                <th>Account</th>
                <th className="num">Unit price</th>
                <th className="num">Total</th>
              </tr>
            </thead>
            <tbody>
              {r.lineItems.map((li) => (
                <tr key={li.position}>
                  <td>{Number(li.quantity)}</td>
                  <td>
                    {li.link ? (
                      <a href={li.link} target="_blank" rel="noreferrer noopener">
                        {li.description}
                      </a>
                    ) : (
                      li.description
                    )}
                    {li.itemNumber && <div className="muted small">#{li.itemNumber}</div>}
                  </td>
                  <td>
                    {li.accountCode}
                    {li.accountName && <div className="muted small">{li.accountName}</div>}
                  </td>
                  <td className="num">{money(li.unitPrice)}</td>
                  <td className="num">{money(li.lineTotal)}</td>
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr>
                <td colSpan={4}>Subtotal</td>
                <td className="num">{money(r.subtotal)}</td>
              </tr>
              <tr>
                <td colSpan={4}>Shipping</td>
                <td className="num">{money(r.shipping)}</td>
              </tr>
              <tr>
                <td colSpan={4}>Tax</td>
                <td className="num">{money(r.tax)}</td>
              </tr>
              <tr className="grand">
                <td colSpan={4}>Total</td>
                <td className="num">{money(r.total)}</td>
              </tr>
            </tfoot>
          </table>
        </div>
      </section>

      <section className="card">
        <h2 className="first">Timeline</h2>
        <Timeline r={r} />
      </section>
    </>
  );
}

function ApproveBar({ api, onUnauthorized, r, onApproved }: { r: PurchaseRequest; onApproved: () => void } & Omit<Props, 'id'>) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();

  const approve = async () => {
    setBusy(true);
    setError(undefined);
    try {
      await api.approve(r.requestId);
      onApproved();
    } catch (err) {
      if (err instanceof UnauthorizedError) return onUnauthorized();
      setError((err as Error).message);
      setBusy(false);
    }
  };

  return (
    <div className="approve">
      <p>This request is waiting for your approval.</p>
      <button onClick={approve} disabled={busy}>
        {busy ? 'Approving…' : `Approve ${money(r.total)}`}
      </button>
      {error && <p className="error">{error}</p>}
    </div>
  );
}

/** Each approver in order, and where each one stands: approved (when), waiting now, or still to come. */
function ApprovalChain({ r }: { r: PurchaseRequest }) {
  return (
    <ol className="chain">
      {r.approvalChain.map((s) => (
        <li key={s.step} className={s.decision ? 'done' : s.current ? 'current' : 'upcoming'}>
          {APPROVER_ROLES[s.role]}: {s.approverName || s.approverEmail}
          <span className="muted small">
            {' · '}
            {s.decision === 'approved' && s.decidedAt
              ? `Approved ${dateTime(s.decidedAt)}`
              : s.current
                ? 'Waiting'
                : 'Not yet'}
          </span>
        </li>
      ))}
    </ol>
  );
}

const ACTIONS: Record<string, string> = { submitted: 'Submitted', approved: 'Approved' };

/** For an approval, which approver gave it, from the step the request was waiting on. */
function approverRole(h: HistoryEntry): string | undefined {
  if (h.action !== 'approved') return undefined;
  if (h.fromStatus === 'awaiting_department_approver') return APPROVER_ROLES.department_approver;
  if (h.fromStatus === 'awaiting_principal') return APPROVER_ROLES.principal;
  return undefined;
}

/** What has happened (the audit log), then who has it now. */
function Timeline({ r }: { r: PurchaseRequest }) {
  const waiting = r.approvalChain.find((s) => s.current);
  const upcoming = waiting ? r.approvalChain.filter((s) => s.step > waiting.step) : [];
  return (
    <ol className="timeline">
      {r.history.map((h, i) => (
        <li key={i} className="done">
          <strong>{ACTIONS[h.action] ?? h.action}</strong> by {h.actorName || h.actorEmail}
          {approverRole(h) && <span className="muted"> · {approverRole(h)}</span>}
          <div className="muted small">
            {dateTime(h.at)}
            {h.toStatus && <> · now {STATUSES[h.toStatus]}</>}
          </div>
          {h.note && <div className="note">{h.note}</div>}
        </li>
      ))}
      {waiting && (
        <li className="current">
          <strong>Waiting on the {APPROVER_ROLES[waiting.role]}</strong> ({waiting.approverName || waiting.approverEmail})
        </li>
      )}
      {upcoming.map((s) => (
        <li key={s.step} className="upcoming">
          Then the {APPROVER_ROLES[s.role]} ({s.approverName || s.approverEmail})
        </li>
      ))}
    </ol>
  );
}
