import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { apiFor, getMe, UnauthorizedError, type Me, type Role } from './api';
import { config } from './config';
import { loadGoogleId } from './google';
import { roleLabel, sortRoles } from './roles';
import { linkProps, useRoute, type Route } from './router';
import { EditRequest, NewRequest } from './views/NewRequest';
import { ReferenceData } from './views/ReferenceData';
import { RequestDetail } from './views/RequestDetail';
import { RequestList } from './views/RequestList';
import { RoleAssignments } from './views/RoleAssignments';

type State =
  | { kind: 'starting' }
  | { kind: 'signed-out'; message?: string }
  | { kind: 'checking' }
  | { kind: 'signed-in'; me: Me; idToken: string };

export function App() {
  const [state, setState] = useState<State>({ kind: 'starting' });
  const buttonRef = useRef<HTMLDivElement>(null);

  // The ID token lives only in memory; on reload Google signs the user back in.
  const onCredential = useCallback(async (idToken: string) => {
    setState({ kind: 'checking' });
    try {
      setState({ kind: 'signed-in', me: await getMe(idToken), idToken });
    } catch (err) {
      const message =
        err instanceof UnauthorizedError
          ? `Sign in with your @${config.schoolDomain} Google account.`
          : `Couldn't load your account: ${(err as Error).message}`;
      setState({ kind: 'signed-out', message });
    }
  }, []);

  useEffect(() => {
    let cancelled = false;
    loadGoogleId()
      .then((gid) => {
        if (cancelled) return;
        gid.initialize({
          client_id: config.googleClientId,
          hd: config.schoolDomain,
          auto_select: true,
          use_fedcm_for_prompt: true,
          callback: ({ credential }) => void onCredential(credential),
        });
        setState({ kind: 'signed-out' });
        gid.prompt();
      })
      .catch((err: Error) => !cancelled && setState({ kind: 'signed-out', message: err.message }));
    return () => {
      cancelled = true;
    };
  }, [onCredential]);

  useEffect(() => {
    if (state.kind === 'signed-out' && buttonRef.current && window.google) {
      window.google.accounts.id.renderButton(buttonRef.current, {
        theme: 'filled_blue',
        size: 'large',
        text: 'signin_with',
      });
    }
  }, [state.kind]);

  const signOut = () => {
    window.google?.accounts.id.disableAutoSelect();
    setState({ kind: 'signed-out' });
  };

  // Google ID tokens last an hour; when n8n stops accepting it, sign in again.
  const onUnauthorized = useCallback(() => {
    setState({ kind: 'signed-out', message: 'Your sign-in expired. Sign in again to continue.' });
    window.google?.accounts.id.prompt();
  }, []);

  return (
    <>
      <header className="bar">
        <div className="brand">
          St. Mary's Academy <span className="accent">Purchasing</span>
        </div>
        {state.kind === 'signed-in' && (
          <button className="link" onClick={signOut}>
            Sign out
          </button>
        )}
      </header>

      {(state.kind === 'starting' || state.kind === 'checking') && (
        <main>
          <p className="muted">Signing you in…</p>
        </main>
      )}

      {state.kind === 'signed-out' && (
        <main>
          <section className="card center">
            <h1>Purchasing Dashboard</h1>
            <p>Sign in with your St. Mary's Academy Google account.</p>
            <div ref={buttonRef} />
            {state.message && <p className="error">{state.message}</p>}
          </section>
        </main>
      )}

      {state.kind === 'signed-in' && (
        <SignedIn me={state.me} idToken={state.idToken} onUnauthorized={onUnauthorized} />
      )}
    </>
  );
}

function SignedIn({ me, idToken, onUnauthorized }: { me: Me; idToken: string; onUnauthorized: () => void }) {
  const route = useRoute();
  const api = useMemo(() => apiFor(idToken), [idToken]);
  const isApprover = me.roles.some((r) => r.role === 'principal' || r.role === 'department_approver');
  const approvesFor = me.roles.filter((r) => r.role === 'department_approver').map((r) => r.departmentName ?? '');
  const holds = (role: Role) => me.roles.some((r) => r.role === role);
  // The tabs only tidy the screen; the database refuses anyone else.
  const seesAll = holds('principal') || holds('accounts_payable') || holds('admin');

  const tab = (to: Route, label: string) => (
    <a className={route.page === to.page ? 'tab active' : 'tab'} {...linkProps(to)}>
      {label}
    </a>
  );

  return (
    <>
      <nav className="tabs">
        {tab({ page: 'my-requests' }, 'My requests')}
        {tab({ page: 'new-request' }, 'New request')}
        {isApprover && tab({ page: 'queue' }, 'Waiting on me')}
        {approvesFor.length > 0 && tab({ page: 'department' }, approvesFor.length === 1 ? approvesFor[0] : 'My Departments')}
        {seesAll && tab({ page: 'all-requests' }, 'All requests')}
        {holds('accounts_payable') && tab({ page: 'to-order' }, 'To order')}
        {holds('accounts_payable') && tab({ page: 'awaiting-receipt' }, 'Not yet Received')}
        {holds('accounts_payable') && tab({ page: 'reference-data' }, 'Accounts & Vendors')}
        {holds('admin') && tab({ page: 'roles' }, 'Roles')}
        <span className="who-small" title={sortRoles(me.roles).map(roleLabel).join(', ')}>
          {me.user.name}
        </span>
      </nav>
      <main>
        {route.page === 'my-requests' && <RequestList api={api} onUnauthorized={onUnauthorized} scope="mine" />}
        {route.page === 'queue' && <RequestList api={api} onUnauthorized={onUnauthorized} scope="awaiting-me" />}
        {route.page === 'department' && (
          <RequestList api={api} onUnauthorized={onUnauthorized} scope="department" departments={approvesFor} />
        )}
        {route.page === 'all-requests' && <RequestList api={api} onUnauthorized={onUnauthorized} scope="all" />}
        {route.page === 'to-order' && <RequestList api={api} onUnauthorized={onUnauthorized} scope="to-order" />}
        {route.page === 'awaiting-receipt' && (
          <RequestList api={api} onUnauthorized={onUnauthorized} scope="awaiting-receipt" />
        )}
        {route.page === 'reference-data' && <ReferenceData api={api} onUnauthorized={onUnauthorized} />}
        {route.page === 'roles' && <RoleAssignments api={api} onUnauthorized={onUnauthorized} />}
        {route.page === 'new-request' && <NewRequest api={api} onUnauthorized={onUnauthorized} />}
        {route.page === 'request' && <RequestDetail api={api} onUnauthorized={onUnauthorized} id={route.id} />}
        {route.page === 'edit-request' && <EditRequest api={api} onUnauthorized={onUnauthorized} id={route.id} />}
        {route.page === 'not-found' && (
          <section className="card">
            <h1>Page not found</h1>
            <a {...linkProps({ page: 'my-requests' })}>Back to my requests</a>
          </section>
        )}
        <Profile me={me} />
      </main>
    </>
  );
}

function Profile({ me }: { me: Me }) {
  return (
    <section className="card profile">
      <div className="who">
        {me.user.picture && <img src={me.user.picture} alt="" referrerPolicy="no-referrer" />}
        <div>
          <strong>{me.user.name}</strong>
          <p className="muted">{me.user.email}</p>
        </div>
      </div>
      <ul className="roles">
        {sortRoles(me.roles).map((r) => (
          <li key={`${r.role}:${r.departmentId ?? ''}`}>{roleLabel(r)}</li>
        ))}
      </ul>
    </section>
  );
}
