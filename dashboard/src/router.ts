import { useEffect, useState } from 'react';

// A tiny router over the History API. CloudFront serves index.html for every
// path under /dashboard/, so email links like /dashboard/requests/12 open here.
const BASE = import.meta.env.BASE_URL.replace(/\/$/, ''); // "/dashboard"

export type Route =
  | { page: 'my-requests' }
  | { page: 'new-request' }
  | { page: 'queue' }
  | { page: 'department' }
  | { page: 'all-requests' }
  | { page: 'to-order' }
  | { page: 'awaiting-receipt' }
  | { page: 'reference-data' }
  | { page: 'roles' }
  | { page: 'request'; id: number }
  | { page: 'edit-request'; id: number }
  | { page: 'not-found' };

export function parse(pathname: string): Route {
  const path = pathname.startsWith(BASE) ? pathname.slice(BASE.length) : pathname;
  const parts = path.split('/').filter(Boolean);
  if (parts.length === 0) return { page: 'my-requests' };
  if (parts[0] === 'requests' && parts.length === 1) return { page: 'my-requests' };
  if (parts[0] === 'requests' && parts[1] === 'new' && parts.length === 2) return { page: 'new-request' };
  if (parts[0] === 'requests' && /^\d+$/.test(parts[1] ?? '') && parts.length === 2)
    return { page: 'request', id: Number(parts[1]) };
  if (parts[0] === 'requests' && /^\d+$/.test(parts[1] ?? '') && parts[2] === 'edit' && parts.length === 3)
    return { page: 'edit-request', id: Number(parts[1]) };
  if (parts[0] === 'queue' && parts.length === 1) return { page: 'queue' };
  if (parts[0] === 'department' && parts.length === 1) return { page: 'department' };
  if (parts[0] === 'all' && parts.length === 1) return { page: 'all-requests' };
  if (parts[0] === 'to-order' && parts.length === 1) return { page: 'to-order' };
  if (parts[0] === 'awaiting-receipt' && parts.length === 1) return { page: 'awaiting-receipt' };
  if (parts[0] === 'manage' && parts.length === 1) return { page: 'reference-data' };
  if (parts[0] === 'roles' && parts.length === 1) return { page: 'roles' };
  return { page: 'not-found' };
}

export function href(route: Route): string {
  switch (route.page) {
    case 'my-requests':
      return `${BASE}/`;
    case 'new-request':
      return `${BASE}/requests/new`;
    case 'queue':
      return `${BASE}/queue`;
    case 'department':
      return `${BASE}/department`;
    case 'all-requests':
      return `${BASE}/all`;
    case 'to-order':
      return `${BASE}/to-order`;
    case 'awaiting-receipt':
      return `${BASE}/awaiting-receipt`;
    case 'reference-data':
      return `${BASE}/manage`;
    case 'roles':
      return `${BASE}/roles`;
    case 'request':
      return `${BASE}/requests/${route.id}`;
    case 'edit-request':
      return `${BASE}/requests/${route.id}/edit`;
    default:
      return `${BASE}/`;
  }
}

export function navigate(route: Route) {
  window.history.pushState(null, '', href(route));
  window.dispatchEvent(new PopStateEvent('popstate'));
  window.scrollTo(0, 0);
}

export function useRoute(): Route {
  const [route, setRoute] = useState(() => parse(window.location.pathname));
  useEffect(() => {
    const onPop = () => setRoute(parse(window.location.pathname));
    window.addEventListener('popstate', onPop);
    return () => window.removeEventListener('popstate', onPop);
  }, []);
  return route;
}

/** An in-app link: plain <a href> for new tabs, client-side navigation otherwise. */
export function linkProps(route: Route) {
  return {
    href: href(route),
    onClick: (e: React.MouseEvent) => {
      if (e.metaKey || e.ctrlKey || e.shiftKey || e.button !== 0) return;
      e.preventDefault();
      navigate(route);
    },
  };
}
