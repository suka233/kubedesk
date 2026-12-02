import type { ApiClient, TokenStore, Tokens, User } from "@kubedesk/api-client";

/** Where the account's token pair lives for the lifetime of the browser tab. */
export const TOKEN_KEY = "kd.web.tokens";

/** Keeps the token pair in memory and mirrors it into `storage`, so a reload stays signed in. */
export function persistentTokenStore(storage: Storage | null): TokenStore {
  let current: Tokens | null = null;
  try {
    const raw = storage?.getItem(TOKEN_KEY);
    if (raw) current = JSON.parse(raw) as Tokens;
  } catch {
    current = null;
  }
  return {
    get: () => current,
    set: (tokens) => {
      current = tokens;
      try {
        if (tokens) storage?.setItem(TOKEN_KEY, JSON.stringify(tokens));
        else storage?.removeItem(TOKEN_KEY);
      } catch {
        // Keep working in memory when storage is unavailable.
      }
    },
  };
}

export interface AccountSnapshot {
  user: User | null;
  /** True while a stored session is being checked after a reload. */
  restoring: boolean;
}

/**
 * Who is signed in, for the device picker. Signing in is optional: connecting by device ID needs
 * no account at all.
 */
export class AccountStore {
  private snapshot: AccountSnapshot;
  private readonly listeners = new Set<() => void>();
  private restoreStarted = false;

  constructor(
    private readonly api: ApiClient,
    private readonly tokens: TokenStore,
  ) {
    this.snapshot = { user: null, restoring: tokens.get() !== null };
  }

  subscribe = (listener: () => void) => {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  };

  getSnapshot = () => this.snapshot;

  private set(snapshot: AccountSnapshot) {
    this.snapshot = snapshot;
    for (const listener of this.listeners) listener();
  }

  /** Validates stored tokens once. A dead session is dropped quietly; an outage keeps them. */
  restore(): void {
    if (this.restoreStarted || this.tokens.get() === null) return;
    this.restoreStarted = true;
    this.api.auth
      .me()
      .then((user) => this.set({ user, restoring: false }))
      .catch((error: unknown) => {
        const status = (error as { status?: number }).status;
        if (status !== 0) this.tokens.set(null);
        this.set({ user: null, restoring: false });
      });
  }

  async login(username: string, password: string, totp?: string): Promise<User> {
    const result = await this.api.auth.login({ username, password, totp });
    this.set({ user: result.user, restoring: false });
    return result.user;
  }

  async logout(): Promise<void> {
    try {
      await this.api.auth.logout();
    } finally {
      this.set({ user: null, restoring: false });
    }
  }

  /** Called by the API client when the refresh token is rejected. */
  handleAuthLost = () => {
    this.set({ user: null, restoring: false });
  };
}
