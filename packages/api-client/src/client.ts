import { ApiError, errorFromResponse } from "./errors";
import type {
  AddressBook,
  AddressBookEntry,
  AddressBookEntryInput,
  AddressBookInput,
  AgentToken,
  AgentTokenInput,
  AuditEvent,
  AuditFilter,
  CreatedAgentToken,
  CreateUserRequest,
  Device,
  DeviceFilter,
  Group,
  GroupInput,
  LoginRequest,
  LoginResponse,
  Page,
  PageParams,
  Policy,
  ServerInfo,
  ServerSettings,
  Session,
  SessionFilter,
  SetupStatus,
  TagCount,
  Tokens,
  TotpSetup,
  UpdateDeviceRequest,
  UpdateUserRequest,
  User,
  Webhook,
  WebhookInput,
} from "./types";

/** Where the client keeps the token pair. Implement it to persist tokens across reloads. */
export interface TokenStore {
  get(): Tokens | null;
  set(tokens: Tokens | null): void;
}

export function memoryTokenStore(initial: Tokens | null = null): TokenStore {
  let current = initial;
  return {
    get: () => current,
    set: (tokens) => {
      current = tokens;
    },
  };
}

export interface ClientOptions {
  /** API base, absolute or root-relative. Defaults to `/api/v1`. */
  baseUrl?: string;
  /** Injectable for tests; defaults to the global `fetch`. */
  fetch?: typeof fetch;
  tokens?: TokenStore;
  /** Called when the refresh token is rejected, meaning the user has to sign in again. */
  onAuthLost?: () => void;
}

type Query = object;

interface RequestOptions {
  query?: Query | undefined;
  body?: unknown;
  /** Attach the bearer token and refresh if the server rejects it. Defaults to true. */
  auth?: boolean;
}

export function createClient(options: ClientOptions = {}) {
  const baseUrl = (options.baseUrl ?? "/api/v1").replace(/\/+$/, "");
  const tokens = options.tokens ?? memoryTokenStore();
  const doFetch: typeof fetch = (input, init) => (options.fetch ?? globalThis.fetch)(input, init);

  function buildUrl(path: string, query?: Query): string {
    const params = new URLSearchParams();
    for (const [key, value] of Object.entries(query ?? {})) {
      if (value === undefined || value === null || value === "") continue;
      params.set(key, String(value));
    }
    const qs = params.toString();
    return `${baseUrl}${path}${qs ? `?${qs}` : ""}`;
  }

  async function sendOnce(
    method: string,
    path: string,
    opts: RequestOptions,
    accessToken: string | null,
  ): Promise<Response> {
    const headers: Record<string, string> = { Accept: "application/json" };
    if (opts.body !== undefined) headers["Content-Type"] = "application/json";
    if (accessToken) headers.Authorization = `Bearer ${accessToken}`;
    try {
      return await doFetch(buildUrl(path, opts.query), {
        method,
        headers,
        body: opts.body === undefined ? null : JSON.stringify(opts.body),
      });
    } catch (cause) {
      throw new ApiError(
        "network_error",
        cause instanceof Error ? cause.message : "Network request failed",
        0,
      );
    }
  }

  let refreshing: Promise<Tokens> | null = null;

  /** Exchanges the refresh token. Concurrent callers share one in-flight exchange. */
  function refresh(): Promise<Tokens> {
    refreshing ??= (async () => {
      const current = tokens.get();
      if (!current) throw new ApiError("unauthenticated", "Not signed in", 401);
      try {
        const next = await request<Tokens>("POST", "/auth/refresh", {
          auth: false,
          body: { refresh_token: current.refresh_token },
        });
        tokens.set(next);
        return next;
      } catch (error) {
        // Only a definite rejection ends the session; outages and 5xx keep the tokens.
        if (error instanceof ApiError && error.status >= 400 && error.status < 500) {
          tokens.set(null);
          options.onAuthLost?.();
        }
        throw error;
      }
    })().finally(() => {
      refreshing = null;
    });
    return refreshing;
  }

  async function send(method: string, path: string, opts: RequestOptions): Promise<Response> {
    const useAuth = opts.auth !== false;
    const usedToken = useAuth ? (tokens.get()?.access_token ?? null) : null;
    const response = await sendOnce(method, path, opts, usedToken);
    if (response.ok) return response;

    const error = await errorFromResponse(response);
    if (!useAuth || error.status !== 401 || error.code !== "unauthenticated") throw error;

    const latest = tokens.get();
    if (!latest) throw error;

    // Another request may have refreshed while this one was in flight.
    let retryToken = latest.access_token;
    if (retryToken === usedToken) {
      try {
        retryToken = (await refresh()).access_token;
      } catch {
        throw error;
      }
    }

    const retry = await sendOnce(method, path, opts, retryToken);
    if (!retry.ok) throw await errorFromResponse(retry);
    return retry;
  }

  async function request<T>(method: string, path: string, opts: RequestOptions = {}): Promise<T> {
    const response = await send(method, path, opts);
    if (response.status === 204) return undefined as T;
    const text = await response.text();
    return (text ? JSON.parse(text) : undefined) as T;
  }

  const get = <T>(path: string, query?: Query) => request<T>("GET", path, { query });
  const post = <T>(path: string, body?: unknown) => request<T>("POST", path, { body });
  const put = <T>(path: string, body?: unknown) => request<T>("PUT", path, { body });
  const patch = <T>(path: string, body?: unknown) => request<T>("PATCH", path, { body });
  const del = (path: string) => request<void>("DELETE", path);

  const enc = encodeURIComponent;

  const wellKnownUrl = (() => {
    const origin = /^https?:\/\//.test(baseUrl) ? new URL(baseUrl).origin : "";
    return `${origin}/.well-known/kubedesk`;
  })();

  return {
    tokens,

    // Unauthenticated endpoints -------------------------------------------------
    setupStatus: () => request<SetupStatus>("GET", "/setup/status", { auth: false }),
    serverInfo: () => request<ServerInfo>("GET", "/server/info", { auth: false }),
    /** Resolves a guest code without consuming it or signing in. */
    resolveGuestLink: (code: string) =>
      request<{ device_id: string }>("GET", `/integrations/sessions/${enc(code)}`, { auth: false }),
    /** The discovery document served next to (not under) the API base. */
    async wellKnown(): Promise<Record<string, unknown>> {
      let response: Response;
      try {
        response = await doFetch(wellKnownUrl, { headers: { Accept: "application/json" } });
      } catch (cause) {
        throw new ApiError("network_error", cause instanceof Error ? cause.message : "", 0);
      }
      if (!response.ok) throw await errorFromResponse(response);
      return (await response.json()) as Record<string, unknown>;
    },

    auth: {
      /** Signs in and stores the token pair. Rejects with code `totp_required` when a code is needed. */
      async login(body: LoginRequest): Promise<LoginResponse> {
        const result = await request<LoginResponse>("POST", "/auth/login", { auth: false, body });
        tokens.set({
          access_token: result.access_token,
          refresh_token: result.refresh_token,
          expires_in: result.expires_in,
        });
        return result;
      },
      refresh,
      /** Revokes the refresh token on the server and always clears local tokens. */
      async logout(): Promise<void> {
        const current = tokens.get();
        try {
          if (current) await post<void>("/auth/logout", { refresh_token: current.refresh_token });
        } finally {
          tokens.set(null);
        }
      },
      me: () => get<User>("/auth/me"),
      totpSetup: () => post<TotpSetup>("/auth/totp/setup"),
      totpEnable: (code: string) => post<void>("/auth/totp/enable", { code }),
      totpDisable: (code: string) => post<void>("/auth/totp/disable", { code }),
    },

    users: {
      list: (params?: PageParams) => get<Page<User>>("/users", params),
      get: (id: string) => get<User>(`/users/${enc(id)}`),
      create: (body: CreateUserRequest) => post<User>("/users", body),
      update: (id: string, body: UpdateUserRequest) => patch<User>(`/users/${enc(id)}`, body),
      remove: (id: string) => del(`/users/${enc(id)}`),
    },

    devices: {
      list: (filter?: DeviceFilter) => get<Page<Device>>("/devices", filter),
      get: (id: string) => get<Device>(`/devices/${enc(id)}`),
      update: (id: string, body: UpdateDeviceRequest) => patch<Device>(`/devices/${enc(id)}`, body),
      /** Admin: releases the ID binding so the device can register again. */
      unbind: (id: string) => del(`/devices/${enc(id)}`),
      claim: (id: string) => post<Device>(`/devices/${enc(id)}/claim`),
      /** Admin: ends every session currently attached to the device. */
      disconnect: (id: string) => post<void>(`/devices/${enc(id)}/disconnect`),
    },

    /** Approves a device registration without assigning an owner. Requires administrator access. */
    approveDevice: (id: string) => post<void>(`/devices/${enc(id)}/approve`),

    groups: {
      list: (params?: PageParams) => get<Page<Group>>("/groups", params),
      create: (body: GroupInput) => post<Group>("/groups", body),
      update: (id: string, body: Partial<GroupInput>) => patch<Group>(`/groups/${enc(id)}`, body),
      remove: (id: string) => del(`/groups/${enc(id)}`),
    },

    tags: {
      list: () => get<TagCount[]>("/tags"),
    },

    addressBooks: {
      list: (params?: PageParams) => get<Page<AddressBook>>("/address-books", params),
      create: (body: AddressBookInput) => post<AddressBook>("/address-books", body),
      update: (id: string, body: Partial<AddressBookInput>) =>
        patch<AddressBook>(`/address-books/${enc(id)}`, body),
      remove: (id: string) => del(`/address-books/${enc(id)}`),
      entries: {
        list: (bookId: string, params?: PageParams) =>
          get<Page<AddressBookEntry>>(`/address-books/${enc(bookId)}/entries`, params),
        create: (bookId: string, body: AddressBookEntryInput) =>
          post<AddressBookEntry>(`/address-books/${enc(bookId)}/entries`, body),
        update: (bookId: string, entryId: string, body: Partial<AddressBookEntryInput>) =>
          patch<AddressBookEntry>(`/address-books/${enc(bookId)}/entries/${enc(entryId)}`, body),
        remove: (bookId: string, entryId: string) =>
          del(`/address-books/${enc(bookId)}/entries/${enc(entryId)}`),
      },
    },

    policies: {
      getGlobal: () => get<Policy>("/policies/global"),
      putGlobal: (policy: Policy) => put<Policy>("/policies/global", policy),
      getGroup: (groupId: string) => get<Policy>(`/policies/groups/${enc(groupId)}`),
      putGroup: (groupId: string, policy: Policy) =>
        put<Policy>(`/policies/groups/${enc(groupId)}`, policy),
    },

    sessions: {
      list: (filter?: SessionFilter) => get<Page<Session>>("/sessions", filter),
      /** Admin: ends a live session. */
      terminate: (id: string) => post<void>(`/sessions/${enc(id)}/terminate`),
    },

    audit: {
      list: (filter?: AuditFilter) => get<Page<AuditEvent>>("/audit", filter),
      /** Returns the filtered audit CSV as sent by the server, including its UTF-8 BOM. */
      async exportCsv(filter?: Omit<AuditFilter, "limit" | "cursor">): Promise<Blob> {
        const response = await send("GET", "/audit/export", {
          query: { ...filter, format: "csv" },
        });
        return response.blob();
      },
    },

    webhooks: {
      list: () => get<Page<Webhook>>("/webhooks"),
      create: (body: WebhookInput) => post<Webhook>("/webhooks", body),
      remove: (id: string) => del(`/webhooks/${enc(id)}`),
    },

    agentTokens: {
      list: () => get<Page<AgentToken>>("/agent-tokens"),
      /** The response carries the plaintext token; it cannot be fetched again. */
      create: (body: AgentTokenInput) => post<CreatedAgentToken>("/agent-tokens", body),
      remove: (id: string) => del(`/agent-tokens/${enc(id)}`),
    },

    settings: {
      get: () => get<ServerSettings>("/settings"),
      put: (settings: ServerSettings) => put<ServerSettings>("/settings", settings),
    },
  };
}

export type ApiClient = ReturnType<typeof createClient>;

/** Follows `next_cursor` until the list is exhausted or `maxPages` pages have been read. */
export async function collectAll<T>(
  fetchPage: (cursor: string | undefined) => Promise<Page<T>>,
  maxPages = 50,
): Promise<{ items: T[]; truncated: boolean }> {
  const items: T[] = [];
  let cursor: string | undefined;
  for (let page = 0; page < maxPages; page++) {
    const result = await fetchPage(cursor);
    items.push(...result.items);
    if (!result.next_cursor) return { items, truncated: false };
    cursor = result.next_cursor;
  }
  return { items, truncated: true };
}
