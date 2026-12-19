import { useMemo, useState } from 'react';
import type { Api, ListScope, RequestStatus, RequestSummary, RequestType } from '../api';
import { dateTime, money, REQUEST_TYPES, STATUSES, statusClass } from '../format';
import { linkProps } from '../router';
import { useLoad } from '../useLoad';

interface Props {
  api: Api;
  onUnauthorized: () => void;
  scope: ListScope;
  /** For the 'department' list: the Departments the user approves for, for the heading. */
  departments?: string[];
}

const COPY: Record<ListScope, { title: string; empty: string; intro?: string; since?: string }> = {
  mine: {
    title: 'My requests',
    empty: "You haven't submitted any Purchase Requests yet.",
  },
  'awaiting-me': {
    title: 'Waiting on you',
    empty: 'Nothing is waiting for your approval.',
  },
  department: {
    title: 'Department requests',
    empty: 'No Purchase Requests have been submitted for your Department yet.',
  },
  all: {
    title: 'All requests',
    empty: 'No Purchase Requests have been submitted yet.',
  },
  'to-order': {
    title: 'To order',
    intro: 'Approved Direct Purchases to buy on the school card, oldest approval first. Mark each one Ordered once it is bought.',
    empty: 'Nothing to order: every approved Direct Purchase has been Ordered.',
    since: 'Approved',
  },
  'awaiting-receipt': {
    title: 'Ordered, not yet Received',
    intro: 'Deliveries to chase, the longest-waiting first.',
    empty: 'Everything Ordered has been Received.',
    since: 'Ordered',
  },
};

/**
 * "My requests" for a Requester, an approver's queue, every request for a Department Approver's
 * Department, every request (the Principal, Accounts Payable and the Admin, with filters), or
 * one of Accounts Payable's action views.
 */
export function RequestList({ api, onUnauthorized, scope, departments }: Props) {
  const [state, reload] = useLoad(() => api.listRequests(scope), onUnauthorized, [api, scope]);
  const [filters, setFilters] = useState<Filters>(NO_FILTERS);
  const copy = COPY[scope];
  const title = scope === 'department' && departments?.length ? `${departments.join(' & ')} requests` : copy.title;
  const filterable = scope === 'all';

  const all = state.kind === 'ready' ? state.data : [];
  const shown = useMemo(() => (filterable ? all.filter((r) => matches(r, filters)) : all), [all, filters, filterable]);

  return (
    <section className="card">
      <div className="card-head">
        <h1>{title}</h1>
        {scope === 'mine' && (
          <a className="button" {...linkProps({ page: 'new-request' })}>
            New request
          </a>
        )}
      </div>
      {copy.intro && <p className="muted">{copy.intro}</p>}
      {filterable && state.kind === 'ready' && all.length > 0 && (
        <FilterBar requests={all} filters={filters} onChange={setFilters} shown={shown.length} />
      )}
      {state.kind === 'loading' && <p className="muted">Loading…</p>}
      {state.kind === 'error' && (
        <p className="error">
          {state.error.message}{' '}
          <button className="text" onClick={reload}>
            Try again
          </button>
        </p>
      )}
      {state.kind === 'ready' && all.length === 0 && <p className="muted">{copy.empty}</p>}
      {state.kind === 'ready' && all.length > 0 && shown.length === 0 && (
        <p className="muted">No requests match these filters.</p>
      )}
      {shown.length > 0 && (
        <ul className="requests">
          {shown.map((r) => (
            <Row key={r.request_id} r={r} showRequester={scope !== 'mine'} since={copy.since} />
          ))}
        </ul>
      )}
    </section>
  );
}

function Row({ r, showRequester, since }: { r: RequestSummary; showRequester: boolean; since?: string }) {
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
          {since && r.status_changed_at && (
            <div className="small waited">
              {since} {dateTime(r.status_changed_at)} · {waited(r.status_changed_at)}
            </div>
          )}
        </div>
        <div className="row-side">
          <span className={statusClass(r.status)}>{STATUSES[r.status]}</span>
          <strong>{money(r.total)}</strong>
        </div>
      </a>
    </li>
  );
}

/** "today", "1 day ago", "12 days ago". */
function waited(iso: string): string {
  const days = Math.floor((Date.now() - new Date(iso).getTime()) / 86_400_000);
  return days <= 0 ? 'today' : days === 1 ? '1 day ago' : `${days} days ago`;
}

// ── Filters (the "All requests" list) ─────────────────────────────────────────
// The list is small enough (a school's requests) to filter in the browser.

interface Filters {
  status: RequestStatus | '';
  type: RequestType | '';
  department: string;
  vendor: string;
  /** Submitted on or after / on or before, as yyyy-mm-dd in school time. */
  from: string;
  to: string;
}

const NO_FILTERS: Filters = { status: '', type: '', department: '', vendor: '', from: '', to: '' };

/** The day a request was submitted, in the school's time zone, as yyyy-mm-dd. */
const schoolDay = (iso: string) => new Date(iso).toLocaleDateString('en-CA', { timeZone: 'America/New_York' });

function matches(r: RequestSummary, f: Filters): boolean {
  const day = schoolDay(r.submitted_at);
  return (
    (!f.status || r.status === f.status) &&
    (!f.type || r.request_type === f.type) &&
    (!f.department || r.department === f.department) &&
    (!f.vendor || r.vendor === f.vendor) &&
    (!f.from || day >= f.from) &&
    (!f.to || day <= f.to)
  );
}

const distinct = (values: string[]) => [...new Set(values)].sort((a, b) => a.localeCompare(b));

function FilterBar({
  requests,
  filters,
  onChange,
  shown,
}: {
  requests: RequestSummary[];
  filters: Filters;
  onChange: (f: Filters) => void;
  shown: number;
}) {
  const departments = useMemo(() => distinct(requests.map((r) => r.department)), [requests]);
  const vendors = useMemo(() => distinct(requests.map((r) => r.vendor)), [requests]);
  const set = <K extends keyof Filters>(key: K, value: Filters[K]) => onChange({ ...filters, [key]: value });
  const active = Object.values(filters).some(Boolean);

  return (
    <div className="filters">
      <label>
        <span>Status</span>
        <select value={filters.status} onChange={(e) => set('status', e.target.value as Filters['status'])}>
          <option value="">Any status</option>
          {(Object.keys(STATUSES) as RequestStatus[]).map((s) => (
            <option key={s} value={s}>
              {STATUSES[s]}
            </option>
          ))}
        </select>
      </label>
      <label>
        <span>Request Type</span>
        <select value={filters.type} onChange={(e) => set('type', e.target.value as Filters['type'])}>
          <option value="">Any type</option>
          {(Object.keys(REQUEST_TYPES) as RequestType[]).map((t) => (
            <option key={t} value={t}>
              {REQUEST_TYPES[t]}
            </option>
          ))}
        </select>
      </label>
      <label>
        <span>Department</span>
        <select value={filters.department} onChange={(e) => set('department', e.target.value)}>
          <option value="">Any Department</option>
          {departments.map((d) => (
            <option key={d}>{d}</option>
          ))}
        </select>
      </label>
      <label>
        <span>Vendor</span>
        <select value={filters.vendor} onChange={(e) => set('vendor', e.target.value)}>
          <option value="">Any Vendor</option>
          {vendors.map((v) => (
            <option key={v}>{v}</option>
          ))}
        </select>
      </label>
      <label>
        <span>Submitted from</span>
        <input type="date" value={filters.from} onChange={(e) => set('from', e.target.value)} />
      </label>
      <label>
        <span>to</span>
        <input type="date" value={filters.to} onChange={(e) => set('to', e.target.value)} />
      </label>
      <div className="filters-foot muted small">
        Showing {shown} of {requests.length}
        {active && (
          <>
            {' · '}
            <button className="text" onClick={() => onChange(NO_FILTERS)}>
              Clear filters
            </button>
          </>
        )}
      </div>
    </div>
  );
}
