import { ApiError, type User } from "@kubedesk/api-client";

/** How this network is allowed to sign in: with a password, or by scanning a code on a phone. */
export type AdminLoginMode = "password" | "qr";

/** A code the browser shows and then polls; `poll_token` proves it started the request. */
export interface QrChallenge {
  qr_id: string;
  qr_payload: string;
  /** RFC 3339 time after which the code no longer works. */
  expires_at: string;
  poll_token: string;
}

/** What an approved scan hands back: an access token only, with a fixed lifetime. */
export interface ScanGrant {
  access_token: string;
  expires_in: number;
  /** RFC 3339 time at which the session ends. It is authoritative. */
  expires_at: string;
  user: User;
}

export type QrPoll =
  | { status: "pending" }
  /** Expired, declined, or already collected: ask for a new code. */
  | { status: "expired" }
  | { status: "approved"; tokens: ScanGrant };

export interface QrApi {
  adminLoginMode(): Promise<AdminLoginMode>;
  start(): Promise<QrChallenge>;
  poll(id: string, pollToken: string): Promise<QrPoll>;
}

export interface QrApiOptions {
  baseUrl: string;
  fetch: typeof fetch;
}

/** The sign-in-by-scan endpoints, which the shared API client does not cover. */
export function createQrApi({ baseUrl, fetch: doFetch }: QrApiOptions): QrApi {
  const base = baseUrl.replace(/\/+$/, "");

  async function request<T>(
    method: "GET" | "POST",
    path: string,
    headers: Record<string, string> = {},
  ): Promise<T> {
    let response: Response;
    try {
      response = await doFetch(`${base}${path}`, {
        method,
        headers: { Accept: "application/json", ...headers },
      });
    } catch (cause) {
      throw new ApiError(
        "network_error",
        cause instanceof Error ? cause.message : "Network request failed",
        0,
      );
    }
    if (!response.ok) {
      const body = (await response.json().catch(() => null)) as {
        error?: { code?: string; message?: string };
      } | null;
      throw new ApiError(
        body?.error?.code ?? `http_${response.status}`,
        body?.error?.message ?? (response.statusText || `HTTP ${response.status}`),
        response.status,
      );
    }
    return (await response.json()) as T;
  }

  return {
    adminLoginMode: async () => {
      const { mode } = await request<{ mode: AdminLoginMode }>("GET", "/auth/admin-login-mode");
      return mode === "qr" ? "qr" : "password";
    },
    start: () => request<QrChallenge>("POST", "/auth/qr/start?admin=true"),
    poll: (id, pollToken) =>
      request<QrPoll>("GET", `/auth/qr/${encodeURIComponent(id)}`, {
        "X-QR-Poll-Token": pollToken,
      }),
  };
}
