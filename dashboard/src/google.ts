// Minimal typing and loader for Google Identity Services (loaded in index.html).
interface CredentialResponse {
  credential: string;
}

interface GoogleId {
  initialize(options: {
    client_id: string;
    callback: (response: CredentialResponse) => void;
    hd?: string;
    auto_select?: boolean;
    use_fedcm_for_prompt?: boolean;
  }): void;
  renderButton(parent: HTMLElement, options: Record<string, unknown>): void;
  prompt(): void;
  disableAutoSelect(): void;
}

declare global {
  interface Window {
    google?: { accounts: { id: GoogleId } };
  }
}

export function loadGoogleId(): Promise<GoogleId> {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const poll = () => {
      if (window.google?.accounts?.id) return resolve(window.google.accounts.id);
      if (Date.now() - started > 10_000) return reject(new Error('Google Sign-In failed to load'));
      setTimeout(poll, 50);
    };
    poll();
  });
}
