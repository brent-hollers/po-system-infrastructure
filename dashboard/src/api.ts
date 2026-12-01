import { config } from './config';

export type Role = 'requester' | 'principal' | 'department_approver' | 'accounts_payable' | 'admin';

export interface RoleAssignment {
  role: Role;
  departmentId: number | null;
  departmentName: string | null;
}

export interface Me {
  user: { email: string; name: string; picture: string | null };
  roles: RoleAssignment[];
}

export class UnauthorizedError extends Error {}

// Every dashboard-api call carries the Google ID token; n8n verifies it.
async function call<T>(path: string, idToken: string): Promise<T> {
  const res = await fetch(`${config.apiBaseUrl}/${path}`, {
    headers: { Authorization: `Bearer ${idToken}` },
  });
  if (res.status === 401) throw new UnauthorizedError('Your sign-in was not accepted.');
  if (!res.ok) throw new Error(`The server returned ${res.status}.`);
  return res.json() as Promise<T>;
}

export const getMe = (idToken: string) => call<Me>('me', idToken);
