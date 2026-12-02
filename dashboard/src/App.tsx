import { useCallback, useEffect, useRef, useState } from 'react';
import { getMe, UnauthorizedError, type Me } from './api';
import { config } from './config';
import { loadGoogleId } from './google';
import { roleLabel, sortRoles } from './roles';

type State =
  | { kind: 'starting' }
  | { kind: 'signed-out'; message?: string }
  | { kind: 'checking' }
  | { kind: 'signed-in'; me: Me };

export function App() {
  const [state, setState] = useState<State>({ kind: 'starting' });
  const buttonRef = useRef<HTMLDivElement>(null);

  // The ID token lives only in memory; on reload Google signs the user back in.
  const onCredential = useCallback(async (idToken: string) => {
    setState({ kind: 'checking' });
    try {
      setState({ kind: 'signed-in', me: await getMe(idToken) });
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

      <main>
        {(state.kind === 'starting' || state.kind === 'checking') && <p className="muted">Signing you in…</p>}

        {state.kind === 'signed-out' && (
          <section className="card center">
            <h1>Purchasing Dashboard</h1>
            <p>Sign in with your St. Mary's Academy Google account.</p>
            <div ref={buttonRef} />
            {state.message && <p className="error">{state.message}</p>}
          </section>
        )}

        {state.kind === 'signed-in' && <Profile me={state.me} />}
      </main>
    </>
  );
}

function Profile({ me }: { me: Me }) {
  return (
    <section className="card">
      <div className="who">
        {me.user.picture && <img src={me.user.picture} alt="" referrerPolicy="no-referrer" />}
        <div>
          <h1>{me.user.name}</h1>
          <p className="muted">{me.user.email}</p>
        </div>
      </div>
      <h2>Your roles</h2>
      <ul className="roles">
        {sortRoles(me.roles).map((r) => (
          <li key={`${r.role}:${r.departmentId ?? ''}`}>{roleLabel(r)}</li>
        ))}
      </ul>
    </section>
  );
}
