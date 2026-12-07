import {
  ApiError,
  type LoginResponse,
  type Page,
  type TokenStore,
  type Tokens,
} from "@kubedesk/api-client";

/** How a sign-in attempt was made. */
export type LoginMethod = "password" | "totp" | "qr" | "refresh" | "external" | "login_link";

export const LOGIN_METHODS: readonly LoginMethod[] = [
  "password",
  "totp",
  "qr",
  "refresh",
  "external",
  "login_link",
];

/** What came of a sign-in attempt. */
export type LoginResult =
  | "success"
  | "failure"
  | "captcha_required"
  | "login_locked"
  | "qr_approved"
  | "qr_denied"
  | "totp_failed";

export const LOGIN_RESULTS: readonly LoginResult[] = [
  "success",
  "failure",
  "captcha_required",
  "login_locked",
  "qr_approved",
  "qr_denied",
  "totp_failed",
];

/** One row of the sign-in log. */
export interface LoginLogEntry {
  id: string;
  /** RFC 3339. */
  at: string;
  /** What was typed, whether or not such an account exists. */
  username: string | null;
  ip: string | null;
  user_agent: string | null;
  method: LoginMethod;
  result: LoginResult;
  /** A machine-readable cause such as `invalid_credentials`, `cooldown` or `captcha_invalid`. */
  reason: string | null;
}

export interface LoginLogFilter {
  username?: string | undefined;
  ip?: string | undefined;
  result?: LoginResult | undefined;
  /** RFC 3339, inclusive. */
  from?: string | undefined;
  to?: string | undefined;
  limit?: number | undefined;
  cursor?: string | undefined;
}

/** A one-time image the visitor has to read before the next password attempt. */
export interface LoginCaptcha {
  captcha_id: string;
  /** The image bytes, base64 encoded. */
  image_base64: string;
  /** For example `image/png`. */
  content_type: string;
  expires_at: string;
}

export interface LoginCredentials {
  username: string;
  password: string;
  totp?: string | undefined;
  captcha_id?: string | undefined;
  captcha_answer?: string | undefined;
}

/** What to release: everything held against one account, or against one address. */
export type UnlockTarget = { username: string } | { ip: string };

/**
 * A sign-in refused for a reason the page can act on. `captcha_required` (403) asks for an
 * image answer; `login_locked` (429) carries the seconds left before passwords are looked at
 * again in `retryAfter`.
 */
export class LoginError extends ApiError {
  readonly retryAfter: number | null;

  constructor(code: string, message: string, status: number, retryAfter: number | null) {
    super(code, message, status);
    this.name = "LoginError";
    this.retryAfter = retryAfter;
  }
}

export interface AccessApi {
  /** Signs in and keeps the token pair. Unlike the shared client, it reports captcha and cooldown. */
  login(credentials: LoginCredentials): Promise<LoginResponse>;
  /** Exchanges an administrator sign-in link and keeps the token pair. */
  loginWithLink(token: string): Promise<LoginResponse>;
  /** A fresh verification image; anyone may ask. */
  captcha(): Promise<LoginCaptcha>;
  loginLogs: {
    list(filter?: LoginLogFilter): Promise<Page<LoginLogEntry>>;
    /** Every row that matches, as CSV. */
    exportCsv(filter?: Omit<LoginLogFilter, "limit" | "cursor">): Promise<Blob>;
  };
  /** Releases an account or an address from its cooldown. */
  unlock(target: UnlockTarget): Promise<void>;
}

export interface AccessApiOptions {
  baseUrl: string;
  fetch: typeof fetch;
  tokens: TokenStore;
  /** Exchanges the refresh token; used once when a management call is refused as expired. */
  refresh: () => Promise<Tokens>;
}

interface Envelope {
  error?: { code?: unknown; message?: unknown; retry_after?: unknown };
}

function seconds(value: unknown): number | null {
  const n = typeof value === "string" ? Number(value) : value;
  return typeof n === "number" && Number.isFinite(n) && n >= 0 ? Math.ceil(n) : null;
}

async function failure(response: Response): Promise<ApiError> {
  const body = (await response.json().catch(() => null)) as Envelope | null;
  const code = typeof body?.error?.code === "string" ? body.error.code : `http_${response.status}`;
  const message =
    typeof body?.error?.message === "string"
      ? body.error.message
      : response.statusText || `HTTP ${response.status}`;
  if (code === "login_locked" || code === "captcha_required") {
    const retryAfter =
      seconds(body?.error?.retry_after) ?? seconds(response.headers.get("Retry-After"));
    return new LoginError(code, message, response.status, retryAfter);
  }
  return new ApiError(code, message, response.status);
}

/** The endpoints for the sign-in protections, which the shared API client does not cover. */
export function createAccessApi({
  baseUrl,
  fetch: doFetch,
  tokens,
  refresh,
}: AccessApiOptions): AccessApi {
  const base = baseUrl.replace(/\/+$/, "");

  async function send(
    method: string,
    path: string,
    options: { query?: object; body?: unknown; token?: string | null } = {},
  ): Promise<Response> {
    const params = new URLSearchParams();
    for (const [key, value] of Object.entries(options.query ?? {})) {
      if (value !== undefined && value !== null && value !== "") params.set(key, String(value));
    }
    const headers: Record<string, string> = { Accept: "application/json" };
    if (options.body !== undefined) headers["Content-Type"] = "application/json";
    if (options.token) headers.Authorization = `Bearer ${options.token}`;
    try {
      return await doFetch(`${base}${path}${params.size ? `?${params}` : ""}`, {
        method,
        headers,
        body: options.body === undefined ? null : JSON.stringify(options.body),
      });
    } catch (cause) {
      throw new ApiError(
        "network_error",
        cause instanceof Error ? cause.message : "Network request failed",
        0,
      );
    }
  }

  /** A management call: bearer token, one refresh when it has expired. */
  async function authed(
    method: string,
    path: string,
    options: { query?: object; body?: unknown } = {},
  ): Promise<Response> {
    const used = tokens.get()?.access_token ?? null;
    let response = await send(method, path, { ...options, token: used });
    if (response.status === 401 && tokens.get()) {
      if (tokens.get()?.access_token === used) await refresh();
      response = await send(method, path, {
        ...options,
        token: tokens.get()?.access_token ?? null,
      });
    }
    if (!response.ok) throw await failure(response);
    return response;
  }

  async function signIn(path: string, body: object): Promise<LoginResponse> {
    const response = await send("POST", path, { body });
    if (!response.ok) throw await failure(response);
    const result = (await response.json()) as LoginResponse;
    tokens.set({
      access_token: result.access_token,
      refresh_token: result.refresh_token,
      expires_in: result.expires_in,
    });
    return result;
  }

  return {
    login: (credentials) => signIn("/auth/login", credentials),
    loginWithLink: (token) => signIn("/auth/login-link", { token }),

    async captcha() {
      const response = await send("GET", "/auth/captcha");
      if (!response.ok) throw await failure(response);
      return (await response.json()) as LoginCaptcha;
    },

    loginLogs: {
      async list(filter) {
        const response = await authed("GET", "/login-logs", { query: filter ?? {} });
        return (await response.json()) as Page<LoginLogEntry>;
      },
      async exportCsv(filter) {
        const response = await authed("GET", "/login-logs/export", {
          query: { ...filter, format: "csv" },
        });
        return response.blob();
      },
    },

    async unlock(target) {
      await authed("POST", "/auth/login/unlock", { body: target });
    },
  };
}
