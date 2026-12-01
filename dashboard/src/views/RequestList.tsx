import type { Api, RequestSummary } from '../api';
import { dateTime, money, REQUEST_TYPES, STATUSES, statusClass } from '../format';
import { linkProps } from '../router';
import { useLoad } from '../useLoad';

interface Props {
  api: Api;
  onUnauthorized: () => void;
  scope: 'mine' | 'awaiting-me';
}

const COPY = {
  mine: {
    title: 'My requests',
    empty: "You haven't submitted any Purchase Requests yet.",
  },
  'awaiting-me': {
    title: 'Waiting on you',
    empty: 'Nothing is waiting for your approval.',
  },
};

/** "My requests" for a Requester, or an approver's queue. */
export function RequestList({ api, onUnauthorized, scope }: Props) {
  const [state, reload] = useLoad(() => api.listRequests(scope), onUnauthorized, [api, scope]);
  const copy = COPY[scope];

  return (
    <section className="card">
      <div className="card-head">
        <h1>{copy.title}</h1>
        {scope === 'mine' && (
          <a className="button" {...linkProps({ page: 'new-request' })}>
            New request
          </a>
        )}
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
      {state.kind === 'ready' && state.data.length === 0 && <p className="muted">{copy.empty}</p>}
      {state.kind === 'ready' && state.data.length > 0 && (
        <ul className="requests">
          {state.data.map((r) => (
            <Row key={r.request_id} r={r} showRequester={scope === 'awaiting-me'} />
          ))}
        </ul>
      )}
    </section>
  );
}

function Row({ r, showRequester }: { r: RequestSummary; showRequester: boolean }) {
  return (
    <li>
      <a {...linkProps({ page: 'request', id: r.request_id })}>
        <div className="row-main">
          <strong>{r.request_number}</strong> <span className="muted">· {REQUEST_TYPES[r.request_type]}</span>
          <div>{r.purpose}</div>
          <div className="muted small">
            {showRequester && <>{r.requester_name || r.requester_email} · </>}
            {r.department} · {r.vendor} · {dateTime(r.submitted_at)}
          </div>
        </div>
        <div className="row-side">
          <span className={statusClass(r.status)}>{STATUSES[r.status]}</span>
          <strong>{money(r.total)}</strong>
        </div>
      </a>
    </li>
  );
}
