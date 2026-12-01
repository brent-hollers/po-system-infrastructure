import { useCallback, useEffect, useState } from 'react';
import { UnauthorizedError } from './api';

export type Loaded<T> =
  | { kind: 'loading' }
  | { kind: 'error'; error: Error }
  | { kind: 'ready'; data: T };

/**
 * Loads data for a view. A rejected sign-in (e.g. the one-hour Google token
 * expired) goes to onUnauthorized instead of showing as an error.
 */
export function useLoad<T>(load: () => Promise<T>, onUnauthorized: () => void, deps: unknown[]) {
  const [state, setState] = useState<Loaded<T>>({ kind: 'loading' });
  const [tick, setTick] = useState(0);

  useEffect(() => {
    let cancelled = false;
    setState({ kind: 'loading' });
    load().then(
      (data) => !cancelled && setState({ kind: 'ready', data }),
      (error: Error) => {
        if (cancelled) return;
        if (error instanceof UnauthorizedError) onUnauthorized();
        else setState({ kind: 'error', error });
      },
    );
    return () => {
      cancelled = true;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [...deps, tick]);

  const reload = useCallback(() => setTick((t) => t + 1), []);
  return [state, reload] as const;
}
