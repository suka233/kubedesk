import {
  type ApiClient,
  ApiError,
  isApiError,
  type TokenStore,
  type Tokens,
  type User,
} from "@kubedesk/api-client";
import type { AccessApi, LoginCredentials } from "./access-api";
import type { QrApi, ScanGrant } from "./qr-api";

/** Where the token pair is persisted between page loads. */
export const TOKEN_KEY = "kd.admin.tokens";

/** Removes a sign-in link from the current history entry before sending any requests. */
export function takeLoginLink(): string | null {
  const url = new URL(window.location.href);
  const token = new URLSearchParams(url.hash.slice(1)).get("login");
  if (token !== null) {
    url.hash = "";
    window.history.replaceState(window.history.state, "", url);
  }
  return token;
}

/** Keeps the token pair in memory and mirrors it into `storage` so a reload stays signed in. */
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

/** A session that came from scanning a code: no refresh token, and it ends at a fixed time. */
export interface ScanSession {
  /** Epoch milliseconds. */
  expiresAt: number;
}

/** Why the visitor was sent back to the sign-in page without asking to leave. */
export type SignInNotice = "scanExpired" | "scanRequired";

export interface AuthSnapshot {
  user: User | null;
  /** Set while the session came from a scan. */
  scan: ScanSession | null;
  notice: SignInNotice | null;
  loginLinkError: unknown;
}

/** What is persisted for a scan session; the extra field marks it and carries its end. */
interface StoredTokens extends Tokens {
  scan_expires_at?: string;
}

/** Holds who is signed in. React reads it through `useAuth`; the router guard reads it directly. */
export class AuthStore {
  private snapshot: AuthSnapshot = { user: null, scan: null, notice: null, loginLinkError: null };
  private readonly listeners = new Set<() => void>();
  private loading: Promise<User | null> | null = null;
  private checking: Promise<void> | null = null;
  private scanTimer: ReturnType<typeof setTimeout> | undefined;

  constructor(
    private readonly api: ApiClient,
    private readonly tokens: TokenStore,
    private readonly qr: Pick<QrApi, "adminLoginMode">,
    private readonly access: Pick<AccessApi, "login" | "loginWithLink">,
  ) {}

  subscribe = (listener: () => void) => {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  };

  getSnapshot = () => this.snapshot;

  private update(patch: Partial<AuthSnapshot>) {
    this.snapshot = { ...this.snapshot, ...patch };
    for (const listener of this.listeners) listener();
  }

  hasTokens(): boolean {
    return this.tokens.get() !== null;
  }

  isScanSession(): boolean {
    return this.snapshot.scan !== null;
  }

  /** Resolves the signed-in user, restoring it from stored tokens on first use. */
  ensureUser(): Promise<User | null> {
    if (this.loading) return this.loading;
    if (this.snapshot.user) return Promise.resolve(this.snapshot.user);
    if (this.snapshot.loginLinkError !== null || !this.hasTokens()) return Promise.resolve(null);
    this.loading = this.restore().finally(() => {
      this.loading = null;
    });
    return this.loading;
  }

  /** Resolves the one-time link before the router decides whether to show the console. */
  redeemLoginLink(token: string): void {
    this.loading = this.access
      .loginWithLink(token)
      .then(({ user }) => this.signInWithAccount(user))
      .catch((error: unknown) => {
        this.update({ loginLinkError: error });
        return null;
      })
      .finally(() => {
        this.loading = null;
      });
  }

  private async restore(): Promise<User | null> {
    const stored = this.tokens.get() as StoredTokens | null;
    const scanEnd = stored?.scan_expires_at ? Date.parse(stored.scan_expires_at) : null;
    if (scanEnd !== null && !(scanEnd > Date.now())) {
      this.dropSession("scanExpired");
      return null;
    }
    try {
      const user = await this.api.auth.me();
      if (user.role !== "admin")
        throw new ApiError("not_admin", "Administrator role required", 403);
      if (scanEnd === null && (await this.passwordSessionIsOutside(user))) {
        await this.api.auth.logout().catch(() => undefined);
        this.dropSession("scanRequired");
        return null;
      }
      this.update({ user, scan: scanEnd === null ? null : { expiresAt: scanEnd }, notice: null });
      if (scanEnd !== null) this.armScanTimer(scanEnd);
      return user;
    } catch (error) {
      // A dead session or a non-admin account ends here; a network blip keeps tokens for later.
      if (!(error instanceof ApiError) || error.status !== 0) {
        if (scanEnd === null) {
          this.tokens.set(null);
          this.update({ user: null });
        } else {
          this.dropSession("scanExpired");
        }
      } else {
        this.update({ user: null });
      }
      return null;
    }
  }

  async login(credentials: LoginCredentials): Promise<User> {
    this.update({ loginLinkError: null });
    const { user } = await this.access.login(credentials);
    return this.signInWithAccount(user);
  }

  private async signInWithAccount(user: User): Promise<User> {
    if (user.role !== "admin") {
      await this.api.auth.logout().catch(() => undefined);
      throw new ApiError("not_admin", "Administrator role required", 403);
    }
    clearTimeout(this.scanTimer);
    this.update({ user, scan: null, notice: null, loginLinkError: null });
    return user;
  }

  /** Asks the server for the signed-in user again, for example after two-step verification was turned on. */
  async reloadUser(): Promise<User> {
    const user = await this.api.auth.me();
    this.update({ user });
    return user;
  }

  /** Starts a session from an approved scan. It has no refresh token and ends at `expires_at`. */
  signInWithScan(grant: ScanGrant): User {
    const parsed = Date.parse(grant.expires_at);
    const expiresAt = Number.isFinite(parsed) ? parsed : Date.now() + grant.expires_in * 1000;
    const stored: StoredTokens = {
      access_token: grant.access_token,
      refresh_token: "",
      expires_in: grant.expires_in,
      scan_expires_at: new Date(expiresAt).toISOString(),
    };
    this.tokens.set(stored);
    this.update({ user: grant.user, scan: { expiresAt }, notice: null, loginLinkError: null });
    this.armScanTimer(expiresAt);
    return grant.user;
  }

  async logout(): Promise<void> {
    try {
      // A scan session has nothing to revoke on the server; it simply ends here.
      if (this.isScanSession()) this.tokens.set(null);
      else await this.api.auth.logout();
    } finally {
      clearTimeout(this.scanTimer);
      this.update({ user: null, scan: null, notice: null });
    }
  }

  /** Called by the API client when the refresh token is rejected. */
  handleAuthLost = () => {
    if (this.isScanSession()) this.dropSession("scanExpired");
    else this.update({ user: null });
  };

  /**
   * Call after an API request answered 404. The server hides management endpoints from sessions
   * it does not accept, so a 404 can mean the session is gone rather than the thing is missing.
   * Asks the server which it is, and only ends the session when it really is gone.
   */
  checkSessionAfterNotFound(): Promise<void> {
    const { user, scan } = this.snapshot;
    if (!user) return Promise.resolve();
    this.checking ??= (
      scan
        ? this.api.auth.me().then(
            () => false,
            (error: unknown) => isApiError(error) && error.status !== 0,
          )
        : this.passwordSessionIsOutside(user)
    )
      .then(async (lost) => {
        if (!lost) return;
        if (!scan) await this.api.auth.logout().catch(() => undefined);
        this.dropSession(scan ? "scanExpired" : "scanRequired");
      })
      .finally(() => {
        this.checking = null;
      });
    return this.checking;
  }

  /** A password session cannot manage the server from a network that requires scanning. */
  private passwordSessionIsOutside(user: User): Promise<boolean> {
    if (user.admin_login_link) return Promise.resolve(false);
    return this.qr.adminLoginMode().then(
      (mode) => mode === "qr",
      () => false,
    );
  }

  private armScanTimer(expiresAt: number) {
    clearTimeout(this.scanTimer);
    this.scanTimer = setTimeout(
      () => this.dropSession("scanExpired"),
      Math.max(0, expiresAt - Date.now()),
    );
  }

  private dropSession(notice: SignInNotice) {
    clearTimeout(this.scanTimer);
    this.tokens.set(null);
    this.update({ user: null, scan: null, notice });
  }
}
