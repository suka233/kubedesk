import { describe, expect, test, vi } from "vitest";
import type { Page, Tokens } from "./index";
import { ApiError, collectAll, createClient, memoryTokenStore } from "./index";

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const errorResponse = (code: string, message: string, status: number) =>
  jsonResponse({ error: { code, message } }, status);

const pair = (n: number): Tokens => ({
  access_token: `access-${n}`,
  refresh_token: `refresh-${n}`,
  expires_in: 900,
});

type FetchMock = ReturnType<typeof vi.fn<typeof fetch>>;

function setup(
  handler: (url: URL, init: RequestInit) => Response | Promise<Response>,
  tokens = pair(1),
) {
  const fetchMock: FetchMock = vi.fn(async (input, init) =>
    handler(new URL(String(input), "https://example.com"), init ?? {}),
  );
  const store = memoryTokenStore(tokens);
  const onAuthLost = vi.fn();
  const client = createClient({ fetch: fetchMock, tokens: store, onAuthLost });
  return { client, fetchMock, store, onAuthLost };
}

const authHeader = (init: RequestInit) => (init.headers as Record<string, string>).Authorization;

describe("requests", () => {
  test("sends the bearer token and serializes only defined query values", async () => {
    const { client, fetchMock } = setup(() => jsonResponse({ items: [], next_cursor: null }));
    await client.devices.list({
      q: "office",
      online: false,
      pending: false,
      group_id: undefined,
      tag: "",
      limit: 25,
    });

    const [url, init] = fetchMock.mock.calls[0] ?? [];
    const parsed = new URL(String(url), "https://example.com");
    expect(parsed.pathname).toBe("/api/v1/devices");
    expect(parsed.searchParams.get("q")).toBe("office");
    expect(parsed.searchParams.get("online")).toBe("false");
    expect(parsed.searchParams.get("pending")).toBe("false");
    expect(parsed.searchParams.get("limit")).toBe("25");
    expect(parsed.searchParams.has("group_id")).toBe(false);
    expect(parsed.searchParams.has("tag")).toBe(false);
    expect(authHeader(init ?? {})).toBe("Bearer access-1");
  });

  test("sends JSON bodies and encodes path segments", async () => {
    const { client, fetchMock } = setup(() => jsonResponse({ id: "a/b" }));
    await client.devices.update("a/b", { alias: "desk", tags: ["x"] });
    const [url, init] = fetchMock.mock.calls[0] ?? [];
    expect(String(url)).toBe("/api/v1/devices/a%2Fb");
    expect(init?.method).toBe("PATCH");
    expect(JSON.parse(String(init?.body))).toEqual({ alias: "desk", tags: ["x"] });
    expect(new Headers(init?.headers).get("Content-Type")).toBe("application/json");
  });

  test("returns undefined for 204 responses", async () => {
    const { client } = setup(() => new Response(null, { status: 204 }));
    await expect(client.devices.disconnect("a1")).resolves.toBeUndefined();
  });

  test("approves a device with an authenticated POST and no body", async () => {
    const { client, fetchMock } = setup(() => new Response(null, { status: 204 }));
    await expect(client.approveDevice("a/b")).resolves.toBeUndefined();
    const [url, init] = fetchMock.mock.calls[0] ?? [];
    expect(url).toBe("/api/v1/devices/a%2Fb/approve");
    expect(init?.method).toBe("POST");
    expect(init?.body).toBeNull();
    expect(authHeader(init ?? {})).toBe("Bearer access-1");
  });

  test("honours a custom base URL", async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResponse({ needs_admin: true }));
    const client = createClient({ baseUrl: "https://kd.example.com/api/v1/", fetch: fetchMock });
    await expect(client.setupStatus()).resolves.toEqual({ needs_admin: true });
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe("https://kd.example.com/api/v1/setup/status");
  });

  test("reads the discovery document next to the API base", async () => {
    const fetchMock = vi.fn<typeof fetch>(async () => jsonResponse({ ok: true }));
    const client = createClient({ baseUrl: "https://kd.example.com/api/v1", fetch: fetchMock });
    await client.wellKnown();
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      "https://kd.example.com/.well-known/kubedesk",
    );
  });
});

describe("errors", () => {
  test("maps the error envelope to ApiError", async () => {
    const { client } = setup(() => errorResponse("device_not_found", "no such device", 404));
    const error = await client.devices.get("zz").catch((e: unknown) => e);
    expect(error).toBeInstanceOf(ApiError);
    expect(error).toMatchObject({
      code: "device_not_found",
      message: "no such device",
      status: 404,
    });
  });

  test.each([401, 502])("falls back to a status code for non-JSON %i failures", async (status) => {
    const { client, fetchMock } = setup(
      () => new Response("<html>request failed</html>", { status }),
    );
    const error = await client.groups.list().catch((e: unknown) => e);
    expect(error).toMatchObject({ code: `http_${status}`, status });
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  test("reports network failures with status 0", async () => {
    const { client } = setup(() => {
      throw new TypeError("Failed to fetch");
    });
    const error = await client.groups.list().catch((e: unknown) => e);
    expect(error).toBeInstanceOf(ApiError);
    expect(error).toMatchObject({ code: "network_error", status: 0 });
  });
});

describe("token refresh", () => {
  test("refreshes once on 401 unauthenticated, stores the new pair and retries", async () => {
    let devicesCalls = 0;
    const { client, fetchMock, store } = setup((url, init) => {
      if (url.pathname === "/api/v1/auth/refresh") {
        expect(JSON.parse(String(init.body))).toEqual({ refresh_token: "refresh-1" });
        return jsonResponse(pair(2));
      }
      devicesCalls++;
      return authHeader(init) === "Bearer access-2"
        ? jsonResponse({ items: [], next_cursor: null })
        : errorResponse("unauthenticated", "expired", 401);
    });

    await expect(client.devices.list()).resolves.toEqual({ items: [], next_cursor: null });
    expect(devicesCalls).toBe(2);
    expect(fetchMock).toHaveBeenCalledTimes(3);
    expect(store.get()).toEqual(pair(2));
  });

  test.each([
    [401, "invalid_credentials"],
    [403, "captcha_required"],
    [429, "login_locked"],
    [401, "totp_required"],
    [403, "unauthenticated"],
  ])("surfaces %i %s without refreshing or retrying", async (status, code) => {
    const message = "Request rejected";
    const { client, fetchMock, store, onAuthLost } = setup((url) =>
      url.pathname === "/api/v1/auth/refresh"
        ? jsonResponse(pair(2))
        : errorResponse(code, message, status),
    );
    await expect(client.auth.totpEnable("000000")).rejects.toMatchObject({ code, message, status });
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(store.get()).toEqual(pair(1));
    expect(onAuthLost).not.toHaveBeenCalled();
  });

  test("concurrent access-token rejections share a single refresh", async () => {
    let refreshCalls = 0;
    const { client } = setup((url, init) => {
      if (url.pathname === "/api/v1/auth/refresh") {
        refreshCalls++;
        return jsonResponse(pair(2));
      }
      return authHeader(init) === "Bearer access-2"
        ? jsonResponse({ items: [], next_cursor: null })
        : errorResponse("unauthenticated", "expired", 401);
    });

    await Promise.all([client.devices.list(), client.groups.list(), client.users.list()]);
    expect(refreshCalls).toBe(1);
  });

  test("gives up if the retried request also rejects the access token", async () => {
    const { client, fetchMock } = setup((url, init) => {
      if (url.pathname === "/api/v1/auth/refresh") return jsonResponse(pair(2));
      const message = authHeader(init) === "Bearer access-2" ? "New token rejected" : "Expired";
      return errorResponse("unauthenticated", message, 401);
    });
    await expect(client.devices.list()).rejects.toMatchObject({
      code: "unauthenticated",
      message: "New token rejected",
      status: 401,
    });
    expect(fetchMock).toHaveBeenCalledTimes(3);
  });

  test("clears tokens and signals when the refresh token is rejected", async () => {
    const { client, store, onAuthLost } = setup((url) =>
      url.pathname === "/api/v1/auth/refresh"
        ? errorResponse("unauthenticated", "Refresh token rejected", 401)
        : errorResponse("unauthenticated", "Expired", 401),
    );
    const error = await client.devices.list().catch((e: unknown) => e);
    expect(error).toMatchObject({ code: "unauthenticated", message: "Expired", status: 401 });
    expect(store.get()).toBeNull();
    expect(onAuthLost).toHaveBeenCalledTimes(1);
  });

  test("keeps the session when the refresh endpoint is temporarily down", async () => {
    const { client, store, onAuthLost } = setup((url) =>
      url.pathname === "/api/v1/auth/refresh"
        ? errorResponse("unavailable", "try later", 503)
        : errorResponse("unauthenticated", "expired", 401),
    );
    await client.devices.list().catch(() => undefined);
    expect(store.get()).toEqual(pair(1));
    expect(onAuthLost).not.toHaveBeenCalled();
  });
});

describe("auth", () => {
  test("login stores the token pair and never tries to refresh", async () => {
    const { client, fetchMock, store } = setup(
      () =>
        jsonResponse({
          ...pair(7),
          user: { id: "u1", username: "root", role: "admin" },
        }),
      null as unknown as Tokens,
    );
    store.set(null);
    const result = await client.auth.login({ username: "root", password: "pw" });
    expect(result.user.username).toBe("root");
    expect(store.get()).toEqual(pair(7));
    expect(authHeader(fetchMock.mock.calls[0]?.[1] ?? {})).toBeUndefined();
  });

  test("login surfaces totp_required without touching the tokens", async () => {
    const { client, fetchMock, store } = setup(() =>
      errorResponse("totp_required", "code needed", 401),
    );
    store.set(null);
    const error = await client.auth
      .login({ username: "root", password: "pw" })
      .catch((e: unknown) => e);
    expect(error).toMatchObject({ code: "totp_required", status: 401 });
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(store.get()).toBeNull();
  });

  test("logout clears local tokens even when the request fails", async () => {
    const { client, store } = setup(() => errorResponse("boom", "boom", 500));
    await client.auth.logout().catch(() => undefined);
    expect(store.get()).toBeNull();
  });
});

describe("helpers", () => {
  test("exportCsv returns the response body as a blob", async () => {
    const { client, fetchMock } = setup(
      () => new Response("id,at\n1,2026-01-01\n", { headers: { "Content-Type": "text/csv" } }),
    );
    const blob = await client.audit.exportCsv({ type: "login", device_id: undefined });
    expect(await blob.text()).toBe("id,at\n1,2026-01-01\n");
    const url = new URL(String(fetchMock.mock.calls[0]?.[0]), "https://example.com");
    expect(url.pathname).toBe("/api/v1/audit/export");
    expect(url.searchParams.get("format")).toBe("csv");
    expect(url.searchParams.get("type")).toBe("login");
  });

  test("collectAll follows cursors and reports truncation", async () => {
    const pages: Record<string, Page<number>> = {
      first: { items: [1, 2], next_cursor: "p2" },
      p2: { items: [3], next_cursor: "p3" },
      p3: { items: [4], next_cursor: null },
    };
    const fetchPage = async (cursor: string | undefined) =>
      pages[cursor ?? "first"] as Page<number>;

    await expect(collectAll(fetchPage)).resolves.toEqual({ items: [1, 2, 3, 4], truncated: false });
    await expect(collectAll(fetchPage, 2)).resolves.toEqual({ items: [1, 2, 3], truncated: true });
  });
});
