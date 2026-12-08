import { useState } from 'react';
import {
  NotFoundError,
  UnauthorizedError,
  type Api,
  type Decision,
  type HistoryEntry,
  type PurchaseRequest,
  type StatusMove,
} from '../api';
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

        <Outcome r={r} />
        {r.canApprove && <DecisionBar api={api} onUnauthorized={onUnauthorized} r={r} onDecided={onChanged} />}
        {r.statusMoves.length > 0 && (
          <StatusMoves api={api} onUnauthorized={onUnauthorized} r={r} onMoved={onChanged} />
        )}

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

/** The latest entry with this action, e.g. the Return or Decline that put the request where it is. */
function latest(r: PurchaseRequest, action: string): HistoryEntry | undefined {
  return [...r.history].reverse().find((h) => h.action === action);
}

/** Why a Returned or Declined request stopped, with the approver's note or reason. */
function Outcome({ r }: { r: PurchaseRequest }) {
  if (r.status !== 'returned' && r.status !== 'declined') return null;
  const h = latest(r, r.status);
  const who = h ? h.actorName || h.actorEmail : 'An approver';
  return (
    <div className={r.status === 'declined' ? 'banner bad' : 'banner waiting'}>
      <strong>
        {r.status === 'declined' ? `Declined by ${who}` : `Returned for changes by ${who}`}
        {h && <span className="muted small"> · {dateTime(h.at)}</span>}
      </strong>
      {h?.note && (
        <div className="note">
          <span className="muted small block">{r.status === 'declined' ? 'Reason' : 'What to change'}</span>
          {h.note}
        </div>
      )}
      {r.canResubmit && (
        <p>
          <a className="button" {...linkProps({ page: 'edit-request', id: r.requestId })}>
            Edit and resubmit
          </a>
        </p>
      )}
      {r.status === 'returned' && !r.canResubmit && <p className="muted small">Waiting for the Requester to edit and resubmit it.</p>}
    </div>
  );
}

const DECISIONS: Record<Exclude<Decision, 'approve'>, { button: string; busy: string; label: string; placeholder: string }> = {
  return: {
    button: 'Return for changes',
    busy: 'Returning…',
    label: 'What should the Requester change?',
    placeholder: 'They will be emailed this note and can edit and resubmit. It then comes back to you.',
  },
  decline: {
    button: 'Decline',
    busy: 'Declining…',
    label: 'Reason for declining',
    placeholder: 'The Requester will be emailed this reason. Declining is final.',
  },
};

/** Approve, Return (with a note) or Decline (with a reason), for the current approver. */
function DecisionBar({ api, onUnauthorized, r, onDecided }: { r: PurchaseRequest; onDecided: () => void } & Omit<Props, 'id'>) {
  const [busy, setBusy] = useState<Decision>();
  const [error, setError] = useState<string>();
  const [open, setOpen] = useState<Exclude<Decision, 'approve'>>();
  const [note, setNote] = useState('');

  const decide = async (decision: Decision) => {
    setBusy(decision);
    setError(undefined);
    try {
      await api.decide(r.requestId, decision, decision === 'approve' ? '' : note);
      onDecided();
    } catch (err) {
      if (err instanceof UnauthorizedError) return onUnauthorized();
      setError((err as Error).message);
      setBusy(undefined);
    }
  };

  const choose = (d: Exclude<Decision, 'approve'> | undefined) => {
    setOpen(d);
    setNote('');
    setError(undefined);
  };

  return (
    <div className="approve">
      <div className="approve-row">
        <p>This request is waiting for your approval.</p>
        <div className="decisions">
          <button onClick={() => decide('approve')} disabled={!!busy || !!open}>
            {busy === 'approve' ? 'Approving…' : `Approve ${money(r.total)}`}
          </button>
          <button className="secondary" onClick={() => choose('return')} disabled={!!busy || open === 'return'}>
            Return
          </button>
          <button className="danger-outline" onClick={() => choose('decline')} disabled={!!busy || open === 'decline'}>
            Decline
          </button>
        </div>
      </div>
      {open && (
        <form
          className="decision-form"
          onSubmit={(e) => {
            e.preventDefault();
            void decide(open);
          }}
        >
          <label>
            <span>
              {DECISIONS[open].label} <span className="req">*</span>
            </span>
            <textarea
              value={note}
              onChange={(e) => setNote(e.target.value)}
              required
              rows={3}
              autoFocus
              placeholder={DECISIONS[open].placeholder}
            />
          </label>
          <div className="actions">
            <button type="button" className="text" onClick={() => choose(undefined)} disabled={!!busy}>
              Cancel
            </button>
            <button type="submit" className={open === 'decline' ? 'danger' : ''} disabled={!!busy || note.trim() === ''}>
              {busy === open ? DECISIONS[open].busy : DECISIONS[open].button}
            </button>
          </div>
        </form>
      )}
      {error && <p className="error">{error}</p>}
    </div>
  );
}

const MOVES: Record<StatusMove, { button: string; busy: string; prompt: (r: PurchaseRequest) => string; noteHint: string }> = {
  ordered: {
    button: 'Mark Ordered',
    busy: 'Marking Ordered…',
    prompt: (r) =>
      r.requestType === 'direct_purchase'
        ? 'Approved and ready to buy on the school card. Mark it Ordered once it is bought; the Requester is emailed.'
        : 'Approved and ready to order. Mark it Ordered once it is placed; the Requester is emailed.',
    noteHint: 'Optional note for the Requester, e.g. expected delivery',
  },
  received: {
    button: 'Mark Received',
    busy: 'Marking Received…',
    prompt: () => 'Ordered. Mark it Received once the goods have arrived.',
    noteHint: 'Optional note, e.g. what arrived',
  },
  closed: {
    button: 'Mark Closed',
    busy: 'Marking Closed…',
    prompt: () => 'Received. Mark it Closed once the money is fully settled (card statement reconciled).',
    noteHint: 'Optional note, e.g. statement month',
  },
};

/** Mark Ordered, Received or Closed: whichever moves the database says this user may make now. */
function StatusMoves({ api, onUnauthorized, r, onMoved }: { r: PurchaseRequest; onMoved: () => void } & Omit<Props, 'id'>) {
  const [busy, setBusy] = useState<StatusMove>();
  const [error, setError] = useState<string>();
  const [note, setNote] = useState('');

  const move = async (to: StatusMove) => {
    setBusy(to);
    setError(undefined);
    try {
      await api.updateStatus(r.requestId, to, note);
      onMoved();
    } catch (err) {
      if (err instanceof UnauthorizedError) return onUnauthorized();
      setError((err as Error).message);
      setBusy(undefined);
    }
  };

  const first = MOVES[r.statusMoves[0]];
  return (
    <div className="approve">
      <div className="approve-row">
        <p>{first.prompt(r)}</p>
        <div className="decisions">
          {r.statusMoves.map((to) => (
            <button key={to} onClick={() => move(to)} disabled={!!busy}>
              {busy === to ? MOVES[to].busy : MOVES[to].button}
            </button>
          ))}
        </div>
      </div>
      <input
        className="move-note"
        value={note}
        onChange={(e) => setNote(e.target.value)}
        placeholder={first.noteHint}
        disabled={!!busy}
        aria-label="Note"
      />
      {error && <p className="error">{error}</p>}
    </div>
  );
}

/** Each approver in order, and where each one stands: approved (when), waiting now, or still to come. */
function ApprovalChain({ r }: { r: PurchaseRequest }) {
  return (
    <ol className="chain">
      {r.approvalChain.map((s) => (
        <li key={s.step} className={s.decision === 'declined' ? 'declined' : s.decision ? 'done' : s.current ? 'current' : 'upcoming'}>
          {APPROVER_ROLES[s.role]}: {s.approverName || s.approverEmail}
          <span className="muted small">
            {' · '}
            {s.decision && s.decidedAt
              ? `${STEP_DECISIONS[s.decision]} ${dateTime(s.decidedAt)}`
              : s.current
                ? 'Waiting'
                : 'Not yet'}
          </span>
        </li>
      ))}
    </ol>
  );
}

const STEP_DECISIONS = { approved: 'Approved', returned: 'Returned', declined: 'Declined' } as const;

const ACTIONS: Record<string, string> = {
  submitted: 'Submitted',
  approved: 'Approved',
  returned: 'Returned for changes',
  declined: 'Declined',
  resubmitted: 'Resubmitted',
  ordered: 'Ordered',
  received: 'Received',
  closed: 'Closed',
};

/** For an approver's decision, which approver made it, from the step the request was waiting on. */
function approverRole(h: HistoryEntry): string | undefined {
  if (!['approved', 'returned', 'declined'].includes(h.action)) return undefined;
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
        <li key={i} className={h.action === 'declined' ? 'declined' : h.action === 'returned' ? 'returned' : 'done'}>
          <strong>{ACTIONS[h.action] ?? h.action}</strong> by {h.actorName || h.actorEmail}
          {approverRole(h) && <span className="muted"> · {approverRole(h)}</span>}
          <div className="muted small">
            {dateTime(h.at)}
            {h.toStatus && <> · now {STATUSES[h.toStatus]}</>}
          </div>
          {h.note && (
            <div className="note">
              {h.action === 'declined' && <span className="muted small block">Reason</span>}
              {h.action === 'returned' && <span className="muted small block">What to change</span>}
              {h.note}
            </div>
          )}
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
