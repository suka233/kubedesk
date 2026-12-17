import type {
  AddressBookEntry,
  AuditEvent,
  AuditType,
  Device,
  Policy,
  Scope,
  Session,
} from "@kubedesk/api-client";
import { delay, HttpResponse, http } from "msw";
import type { LoginLogEntry } from "../app/access-api";
import { db, type MockUser, nearbyPermissionDefaults } from "./db";
import { DEMO_ACCOUNT } from "./demo-account";

/** Simulated network latency in milliseconds. Tests set it to 0. */
let latency = 220;
export function setMockLatency(ms: number) {
  latency = ms;
}

const ACCESS_TTL_SECONDS = 900;
const API = "/api/v1";

function fail(status: number, code: string, message: string) {
  return HttpResponse.json({ error: { code, message } }, { status });
}
const notFound = (what: string) => fail(404, "not_found", `${what} not found`);
const fail401 = (code: string, message: string) => fail(401, code, message);

function nextId(prefix: string): string {
  db.counter += 1;
  return `${prefix}_${db.counter}`;
}

function randomToken(prefix: string, length = 32): string {
  const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789";
  let out = "";
  for (let i = 0; i < length; i++) out += alphabet[Math.floor(Math.random() * alphabet.length)];
  return `${prefix}${out}`;
}

/** Mints a token pair for a seeded user, as a successful sign-in would. */
export function issueTokens(user: MockUser) {
  const access_token = randomToken("access_");
  const refresh_token = randomToken("refresh_");
  db.accessTokens.set(access_token, {
    userId: user.id,
    expiresAt: Date.now() + ACCESS_TTL_SECONDS * 1000,
  });
  db.refreshTokens.set(refresh_token, user.id);
  return { access_token, refresh_token, expires_in: ACCESS_TTL_SECONDS };
}

function publicUser(user: MockUser) {
  const { password: _password, ...rest } = user;
  return rest;
}

/** Mints the session an approved scan produces: an access token only, with a fixed end. */
export function issueScanSession(user: MockUser) {
  const access_token = randomToken("scan_");
  const expiresAt = Date.now() + db.scanTtlSeconds * 1000;
  db.accessTokens.set(access_token, { userId: user.id, expiresAt, scan: true });
  return {
    access_token,
    expires_in: db.scanTtlSeconds,
    expires_at: new Date(expiresAt).toISOString(),
    user: publicUser(user),
  };
}

/** Plays the phone: approves every code still waiting, as the first seeded admin. */
export function approvePendingQrLogins() {
  const admin = db.users.find((u) => u.role === "admin");
  if (!admin) return;
  for (const login of db.qrLogins.values()) {
    if (login.expiresAt > Date.now() && !login.approvedUserId) login.approvedUserId = admin.id;
  }
}

/** Plays the phone declining: every code still waiting is dropped. */
export function rejectPendingQrLogins() {
  for (const [id, login] of db.qrLogins) {
    if (!login.approvedUserId) db.qrLogins.delete(id);
  }
}

function currentUser(request: Request): MockUser | null {
  const header = request.headers.get("Authorization");
  const token = header?.startsWith("Bearer ") ? header.slice(7) : null;
  const entry = token ? db.accessTokens.get(token) : undefined;
  if (!entry || entry.expiresAt < Date.now()) return null;
  return db.users.find((u) => u.id === entry.userId) ?? null;
}

function isScanSession(request: Request): boolean {
  const header = request.headers.get("Authorization");
  const token = header?.startsWith("Bearer ") ? header.slice(7) : null;
  const entry = token ? db.accessTokens.get(token) : undefined;
  return entry?.scan === true && entry.expiresAt >= Date.now();
}

const unauthorized = () => fail(401, "unauthenticated", "A valid bearer token is required");
const forbidden = () => fail(403, "forbidden", "Administrator role required");

/** Wraps a resolver with the latency and admin check shared by almost every endpoint. */
function guarded<
  A extends { request: Request; params: Record<string, string | readonly string[] | undefined> },
>(resolver: (args: A, user: MockUser) => Response | Promise<Response>) {
  return async (args: A) => {
    await delay(latency);
    const user = currentUser(args.request);
    // From outside the allowed networks the server pretends the management API does not exist,
    // unless the caller holds a session that came from a scan.
    if (db.adminLoginMode === "qr" && !isScanSession(args.request)) {
      return fail(404, "not_found", "Not Found");
    }
    if (!user) return unauthorized();
    if (user.role !== "admin") return forbidden();
    return resolver(args, user);
  };
}

function page<T>(items: T[], url: URL) {
  const limit = Math.min(Number(url.searchParams.get("limit")) || 50, 200);
  const start = Number(atob(url.searchParams.get("cursor") ?? btoa("0"))) || 0;
  const slice = items.slice(start, start + limit);
  const next = start + limit < items.length ? btoa(String(start + limit)) : null;
  return HttpResponse.json({ items: slice, next_cursor: next });
}

function recordAudit(
  type: AuditType,
  actor: AuditEvent["actor"],
  detail: Record<string, unknown>,
  deviceId?: string,
) {
  db.audit.unshift({
    id: nextId("e"),
    at: new Date().toISOString(),
    type,
    actor,
    ...(deviceId ? { device_id: deviceId } : {}),
    detail,
  });
}

const withCounts = () =>
  db.groups.map((g) => ({
    ...g,
    device_count: db.devices.filter((d) => d.group_id === g.id).length,
  }));

function matchesDevice(device: Device, params: URLSearchParams): boolean {
  const q = params.get("q")?.trim().toLowerCase();
  if (q) {
    const haystack = [device.id, device.name, device.alias, device.owner?.username, ...device.tags]
      .filter(Boolean)
      .join(" ")
      .toLowerCase();
    if (!haystack.includes(q)) return false;
  }
  const online = params.get("online");
  if (online !== null && device.online !== (online === "true")) return false;
  const group = params.get("group_id");
  if (group && device.group_id !== group) return false;
  const tag = params.get("tag");
  if (tag && !device.tags.includes(tag)) return false;
  const owner = params.get("owner_id");
  if (owner && device.owner?.id !== owner) return false;
  return true;
}

function matchesAudit(event: AuditEvent, params: URLSearchParams): boolean {
  const type = params.get("type");
  if (type && event.type !== type) return false;
  const actor = params.get("actor")?.toLowerCase();
  if (actor) {
    const names = [
      event.actor.user_id,
      event.actor.device_id,
      event.actor.agent_token_id,
      typeof event.detail.username === "string" ? event.detail.username : undefined,
      db.users.find((u) => u.id === event.actor.user_id)?.username,
    ];
    if (!names.some((n) => n?.toLowerCase().includes(actor))) return false;
  }
  const device = params.get("device_id");
  if (device && event.device_id !== device) return false;
  const from = params.get("from");
  if (from && event.at < from) return false;
  const to = params.get("to");
  if (to && event.at > to) return false;
  return true;
}

function csvCell(value: unknown): string {
  const text = typeof value === "string" ? value : JSON.stringify(value ?? "");
  return /[",\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
}

const CAPTCHA_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

/** Draws the characters on a noisy strip, the way the real server's image looks to a reader. */
function captchaPicture(text: string): string {
  const r = (min: number, max: number) => min + Math.random() * (max - min);
  const colors = ["#2f5bea", "#12744a", "#94560a", "#c0292b", "#5b3fb0"];
  const lines = Array.from({ length: 6 }, () => {
    const color = colors[Math.floor(Math.random() * colors.length)];
    return `<path d="M${r(0, 20).toFixed(0)} ${r(4, 44).toFixed(0)} Q${r(60, 100).toFixed(0)} ${r(0, 48).toFixed(0)} ${r(140, 164).toFixed(0)} ${r(4, 44).toFixed(0)}" stroke="${color}" stroke-opacity=".45" stroke-width="1.4" fill="none"/>`;
  });
  const dots = Array.from(
    { length: 28 },
    () =>
      `<circle cx="${r(2, 162).toFixed(0)}" cy="${r(2, 46).toFixed(0)}" r="${r(0.6, 1.4).toFixed(1)}" fill="#566074" fill-opacity=".5"/>`,
  );
  const glyphs = [...text].map((char, i) => {
    const color = colors[Math.floor(Math.random() * colors.length)];
    return `<text x="${(14 + i * 28).toFixed(0)}" y="${r(31, 38).toFixed(0)}" font-size="${r(26, 32).toFixed(0)}" font-weight="700" font-family="ui-monospace,Menlo,Consolas,monospace" fill="${color}" transform="rotate(${r(-18, 18).toFixed(0)} ${14 + i * 28} 30)">${char}</text>`;
  });
  return `<svg xmlns="http://www.w3.org/2000/svg" width="164" height="48" viewBox="0 0 164 48"><rect width="164" height="48" fill="#f3f5fa"/>${lines.join("")}${glyphs.join("")}${dots.join("")}</svg>`;
}

/** Writes one line of the sign-in log, as the server does for every attempt. */
function recordLogin(
  request: Request,
  username: string | null,
  method: LoginLogEntry["method"],
  result: LoginLogEntry["result"],
  reason?: string,
) {
  db.loginLogs.unshift({
    id: nextId("l"),
    at: new Date().toISOString(),
    username,
    ip: "192.0.2.1",
    user_agent: request.headers.get("User-Agent"),
    method,
    result,
    reason: reason ?? null,
  });
}

function matchesLoginLog(entry: LoginLogEntry, params: URLSearchParams): boolean {
  const username = params.get("username");
  if (username && entry.username !== username) return false;
  const ip = params.get("ip");
  if (ip && entry.ip !== ip) return false;
  const result = params.get("result");
  if (result && entry.result !== result) return false;
  const from = params.get("from");
  if (from && entry.at < from) return false;
  const to = params.get("to");
  if (to && entry.at > to) return false;
  return true;
}

const bodyOf = async <T>(request: Request) => (await request.json()) as T;

async function readPolicy(request: Request): Promise<Policy> {
  const policy = await bodyOf<Policy>(request);
  return { ...policy, permissions: { ...nearbyPermissionDefaults, ...policy.permissions } };
}

export const handlers = [
  // ---- unauthenticated ---------------------------------------------------------
  http.get(`${API}/setup/status`, async () => {
    await delay(latency);
    return HttpResponse.json({ needs_admin: db.needsAdmin });
  }),
  http.get(`${API}/server/info`, async () => {
    await delay(latency);
    return HttpResponse.json(db.serverInfo);
  }),
  http.get("/.well-known/kubedesk", async () => {
    await delay(latency);
    return HttpResponse.json({
      name: db.settings.server_name,
      version: db.serverInfo.version,
      api: `${db.settings.public_url}/api/v1`,
      key_fingerprint: db.serverInfo.fingerprint,
    });
  }),

  // ---- auth ----------------------------------------------------------------------
  http.get(`${API}/auth/admin-login-mode`, async () => {
    await delay(latency);
    return HttpResponse.json({ mode: db.adminLoginMode });
  }),
  http.post(`${API}/auth/qr/start`, async ({ request }) => {
    await delay(latency);
    if (new URL(request.url).searchParams.get("admin") !== "true") {
      return fail(400, "bad_request", "Only administrator codes are available here");
    }
    const id = randomToken("qr", 32);
    const pollToken = randomToken("poll", 32);
    const expiresAt = Date.now() + db.qrTtlMs;
    db.qrLogins.set(id, { pollToken, expiresAt, approvedUserId: null });
    const payload = new URL(`kubedesk://login/${id}`);
    payload.searchParams.set("v", "1");
    payload.searchParams.set("server", "https://kubedesk.example.com");
    payload.searchParams.set("fp", db.serverInfo.fingerprint);
    payload.searchParams.set("expires", String(expiresAt));
    payload.searchParams.set("admin", "true");
    return HttpResponse.json({
      qr_id: id,
      qr_payload: payload.href,
      expires_at: new Date(expiresAt).toISOString(),
      poll_token: pollToken,
    });
  }),
  http.get(`${API}/auth/qr/:id`, async ({ request, params }) => {
    await delay(latency);
    const id = String(params.id);
    const login = db.qrLogins.get(id);
    if (!login || login.expiresAt <= Date.now()) return HttpResponse.json({ status: "expired" });
    if (request.headers.get("X-QR-Poll-Token") !== login.pollToken) {
      return fail(401, "unauthenticated", "A valid bearer token is required");
    }
    if (!login.approvedUserId) return HttpResponse.json({ status: "pending" });
    // A code can be collected once.
    db.qrLogins.delete(id);
    const user = db.users.find((u) => u.id === login.approvedUserId);
    if (!user) return HttpResponse.json({ status: "expired" });
    return HttpResponse.json({ status: "approved", tokens: issueScanSession(user) });
  }),
  http.get(`${API}/auth/captcha`, async () => {
    await delay(latency);
    const text = Array.from(
      { length: 5 },
      () => CAPTCHA_ALPHABET[Math.floor(Math.random() * CAPTCHA_ALPHABET.length)],
    ).join("");
    const id = randomToken("cap_", 16);
    db.loginProtection.captchas.set(id, text);
    return HttpResponse.json({
      captcha_id: id,
      image_base64: btoa(captchaPicture(text)),
      content_type: "image/svg+xml",
      expires_at: new Date(Date.now() + 120_000).toISOString(),
    });
  }),
  http.post(`${API}/auth/login`, async ({ request }) => {
    await delay(latency);
    const body = await bodyOf<{
      username: string;
      password: string;
      totp?: string;
      captcha_id?: string;
      captcha_answer?: string;
    }>(request);
    const protection = db.loginProtection;
    const user = db.users.find((u) => u.username === body.username);
    const method = body.totp ? "totp" : "password";

    // Every wrong guess counts, and the fifth one starts a cooldown.
    const wrongGuess = (
      result: "failure" | "totp_failed",
      reason: string,
      response: () => Response,
    ) => {
      protection.failures += 1;
      recordLogin(request, body.username, method, result, reason);
      if (protection.failures % 5 === 0) {
        protection.lockedUntil = Date.now() + protection.lockSeconds * 1000;
        recordLogin(request, body.username, method, "login_locked", "cooldown");
        return lockedResponse();
      }
      return response();
    };
    const lockedResponse = () => {
      const seconds = Math.max(1, Math.ceil(((protection.lockedUntil ?? 0) - Date.now()) / 1000));
      return HttpResponse.json(
        {
          error: {
            code: "login_locked",
            message: "Too many attempts. Try again later.",
            retry_after: seconds,
          },
        },
        { status: 429, headers: { "Retry-After": String(seconds) } },
      );
    };

    if (protection.lockedUntil && protection.lockedUntil > Date.now()) {
      recordLogin(request, body.username, method, "login_locked", "cooldown");
      return lockedResponse();
    }
    protection.lockedUntil = null;

    if (protection.failures >= 3) {
      const wanted = body.captcha_id ? protection.captchas.get(body.captcha_id) : undefined;
      if (body.captcha_id) protection.captchas.delete(body.captcha_id);
      const needed = () =>
        HttpResponse.json(
          {
            error: {
              code: "captcha_required",
              message: body.captcha_id
                ? "The image answer was wrong or expired. Request a new image."
                : "Answer the verification image to continue.",
              captcha_url: `${API}/auth/captcha`,
            },
          },
          { status: 403 },
        );
      if (!body.captcha_id || !body.captcha_answer) {
        recordLogin(request, body.username, method, "captcha_required", "captcha_missing");
        return needed();
      }
      if (wanted?.toLowerCase() !== body.captcha_answer.trim().toLowerCase()) {
        protection.failures += 1;
        recordLogin(request, body.username, method, "captcha_required", "captcha_invalid");
        return needed();
      }
    }

    if (!user || user.password !== body.password) {
      return wrongGuess("failure", "invalid_credentials", () =>
        fail401("invalid_credentials", "Incorrect username or password"),
      );
    }
    if (user.disabled) return fail(403, "account_disabled", "This account is disabled");
    if (user.totp_enabled) {
      if (!body.totp) {
        recordLogin(request, body.username, "totp", "failure", "totp_required");
        return fail401("totp_required", "A verification code is required");
      }
      if (body.totp !== DEMO_ACCOUNT.totp) {
        // The server answers a wrong code like a wrong password.
        return wrongGuess("totp_failed", "invalid_totp", () =>
          fail401("invalid_credentials", "Incorrect username, password or verification code"),
        );
      }
    }
    protection.failures = 0;
    user.last_login_at = new Date().toISOString();
    recordLogin(request, user.username, method, "success");
    recordAudit(
      "login",
      { user_id: user.id },
      { username: user.username, ip: "192.0.2.1", method: "password" },
    );
    return HttpResponse.json({ ...issueTokens(user), user: publicUser(user) });
  }),
  http.post(
    `${API}/auth/login/unlock`,
    guarded(async ({ request }, admin) => {
      // Only a network that may manage the server can release a cooldown, never a scanned session.
      if (isScanSession(request)) return fail(404, "not_found", "Not Found");
      const body = await bodyOf<{ username?: string; ip?: string }>(request);
      if (!body.username && !body.ip) return fail(400, "bad_request", "Name an account or an IP");
      db.loginProtection.failures = 0;
      db.loginProtection.lockedUntil = null;
      recordAudit(
        "admin_action",
        { user_id: admin.id },
        { action: "login.unlock", target: body.username ?? body.ip },
      );
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.post(`${API}/auth/totp/setup`, async ({ request }) => {
    await delay(latency);
    const user = currentUser(request);
    if (!user) return unauthorized();
    const secret = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP";
    return HttpResponse.json({
      secret,
      otpauth_url: `otpauth://totp/KubeDesk:${user.username}?secret=${secret}&issuer=KubeDesk`,
    });
  }),
  http.post(`${API}/auth/totp/enable`, async ({ request }) => {
    await delay(latency);
    const user = currentUser(request);
    if (!user) return unauthorized();
    const { code } = await bodyOf<{ code: string }>(request);
    if (code !== DEMO_ACCOUNT.totp) {
      return fail401("invalid_credentials", "Incorrect username, password or verification code");
    }
    user.totp_enabled = true;
    return new HttpResponse(null, { status: 204 });
  }),
  http.post(`${API}/auth/refresh`, async ({ request }) => {
    await delay(latency);
    const { refresh_token } = await bodyOf<{ refresh_token: string }>(request);
    const userId = db.refreshTokens.get(refresh_token);
    const user = db.users.find((u) => u.id === userId);
    if (!user) return fail(401, "invalid_refresh_token", "Refresh token is invalid or revoked");
    db.refreshTokens.delete(refresh_token);
    return HttpResponse.json(issueTokens(user));
  }),
  http.post(`${API}/auth/logout`, async ({ request }) => {
    await delay(latency);
    const body = await bodyOf<{ refresh_token?: string }>(request).catch(
      () => ({}) as { refresh_token?: string },
    );
    if (body.refresh_token) db.refreshTokens.delete(body.refresh_token);
    return new HttpResponse(null, { status: 204 });
  }),
  http.get(`${API}/auth/me`, async ({ request }) => {
    await delay(latency);
    const user = currentUser(request);
    return user ? HttpResponse.json(publicUser(user)) : unauthorized();
  }),

  // ---- users -----------------------------------------------------------------------
  http.get(
    `${API}/users`,
    guarded(({ request }) => page(db.users.map(publicUser), new URL(request.url))),
  ),
  http.post(
    `${API}/users`,
    guarded(async ({ request }) => {
      const body = await bodyOf<{
        username: string;
        password: string;
        role: MockUser["role"];
        display_name: string;
      }>(request);
      if (db.users.some((u) => u.username === body.username)) {
        return fail(409, "username_taken", "That username is already in use");
      }
      const user: MockUser = {
        id: nextId("u"),
        username: body.username,
        display_name: body.display_name,
        role: body.role,
        password: body.password,
        disabled: false,
        totp_enabled: false,
        created_at: new Date().toISOString(),
        last_login_at: null,
      };
      db.users.push(user);
      return HttpResponse.json(publicUser(user), { status: 201 });
    }),
  ),
  http.get(
    `${API}/users/:id`,
    guarded(({ params }) => {
      const user = db.users.find((u) => u.id === params.id);
      return user ? HttpResponse.json(publicUser(user)) : notFound("User");
    }),
  ),
  http.patch(
    `${API}/users/:id`,
    guarded(async ({ params, request }) => {
      const user = db.users.find((u) => u.id === params.id);
      if (!user) return notFound("User");
      const body = await bodyOf<Partial<MockUser>>(request);
      if (body.role !== undefined) user.role = body.role;
      if (body.display_name !== undefined) user.display_name = body.display_name;
      if (body.disabled !== undefined) user.disabled = body.disabled;
      if (body.password) user.password = body.password;
      return HttpResponse.json(publicUser(user));
    }),
  ),
  http.delete(
    `${API}/users/:id`,
    guarded(({ params }) => {
      const index = db.users.findIndex((u) => u.id === params.id);
      if (index < 0) return notFound("User");
      db.users.splice(index, 1);
      return new HttpResponse(null, { status: 204 });
    }),
  ),

  // ---- devices ---------------------------------------------------------------------
  http.get(
    `${API}/devices`,
    guarded(({ request }) => {
      const url = new URL(request.url);
      const pending = url.searchParams.get("pending");
      if (pending && pending !== "true" && pending !== "false") {
        return fail(400, "invalid_request", "Expected true or false");
      }
      const rows = db.devices
        .filter(
          (d) =>
            (!pending || d.pending_approval === (pending === "true")) &&
            matchesDevice(d, url.searchParams),
        )
        .sort((a, b) => a.name.localeCompare(b.name));
      return page(rows, url);
    }),
  ),
  http.get(
    `${API}/devices/:id`,
    guarded(({ params }) => {
      const device = db.devices.find((d) => d.id === params.id);
      return device ? HttpResponse.json(device) : notFound("Device");
    }),
  ),
  http.patch(
    `${API}/devices/:id`,
    guarded(async ({ params, request }) => {
      const device = db.devices.find((d) => d.id === params.id);
      if (!device) return notFound("Device");
      const body = await bodyOf<{
        alias?: string | null;
        group_id?: string | null;
        tags?: string[];
        owner_id?: string | null;
      }>(request);
      if (body.alias !== undefined) device.alias = body.alias || null;
      if (body.group_id !== undefined) device.group_id = body.group_id;
      if (body.tags !== undefined) device.tags = body.tags;
      if (body.owner_id !== undefined) {
        const owner = db.users.find((u) => u.id === body.owner_id);
        device.owner = owner ? { id: owner.id, username: owner.username } : null;
        if (owner) device.pending_approval = false;
      }
      return HttpResponse.json(device);
    }),
  ),
  http.delete(
    `${API}/devices/:id`,
    guarded(({ params }, user) => {
      const index = db.devices.findIndex((d) => d.id === params.id);
      if (index < 0) return notFound("Device");
      db.devices.splice(index, 1);
      recordAudit(
        "admin_action",
        { user_id: user.id },
        { action: "device.unbind", target: String(params.id) },
        String(params.id),
      );
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.post(
    `${API}/devices/:id/approve`,
    guarded(({ params }, user) => {
      const device = db.devices.find((d) => d.id === params.id);
      if (!device) return notFound("Device");
      device.pending_approval = false;
      recordAudit(
        "admin_action",
        { user_id: user.id },
        { action: "device_approved", id: device.id },
        device.id,
      );
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.post(
    `${API}/devices/:id/disconnect`,
    guarded(({ params }, user) => {
      const device = db.devices.find((d) => d.id === params.id);
      if (!device) return notFound("Device");
      const ended = new Date().toISOString();
      for (const s of db.sessions) if (s.device_id === device.id && !s.ended_at) s.ended_at = ended;
      recordAudit(
        "admin_action",
        { user_id: user.id },
        { action: "device.disconnect", target: device.id },
        device.id,
      );
      return new HttpResponse(null, { status: 204 });
    }),
  ),

  // ---- groups & tags -----------------------------------------------------------------
  http.get(
    `${API}/groups`,
    guarded(({ request }) => page(withCounts(), new URL(request.url))),
  ),
  http.post(
    `${API}/groups`,
    guarded(async ({ request }) => {
      const body = await bodyOf<{ name: string; description: string }>(request);
      const group = {
        id: nextId("g"),
        name: body.name,
        description: body.description ?? "",
        device_count: 0,
      };
      db.groups.push(group);
      return HttpResponse.json(group, { status: 201 });
    }),
  ),
  http.patch(
    `${API}/groups/:id`,
    guarded(async ({ params, request }) => {
      const group = db.groups.find((g) => g.id === params.id);
      if (!group) return notFound("Group");
      Object.assign(group, await bodyOf<{ name?: string; description?: string }>(request));
      return HttpResponse.json(withCounts().find((g) => g.id === group.id));
    }),
  ),
  http.delete(
    `${API}/groups/:id`,
    guarded(({ params }) => {
      const index = db.groups.findIndex((g) => g.id === params.id);
      if (index < 0) return notFound("Group");
      db.groups.splice(index, 1);
      for (const d of db.devices) if (d.group_id === params.id) d.group_id = null;
      delete db.groupPolicies[String(params.id)];
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.get(
    `${API}/tags`,
    guarded(() => {
      const counts = new Map<string, number>();
      for (const d of db.devices)
        for (const tag of d.tags) counts.set(tag, (counts.get(tag) ?? 0) + 1);
      return HttpResponse.json(
        [...counts]
          .map(([tag, count]) => ({ tag, count }))
          .sort((a, b) => b.count - a.count || a.tag.localeCompare(b.tag)),
      );
    }),
  ),

  // ---- address books -------------------------------------------------------------------
  http.get(
    `${API}/address-books`,
    guarded(({ request }) => page(db.addressBooks, new URL(request.url))),
  ),
  http.post(
    `${API}/address-books`,
    guarded(async ({ request }) => {
      const body = await bodyOf<{ name: string; shared_with: string[] }>(request);
      const book = { id: nextId("ab"), name: body.name, shared_with: body.shared_with ?? [] };
      db.addressBooks.push(book);
      db.entries[book.id] = [];
      return HttpResponse.json(book, { status: 201 });
    }),
  ),
  http.patch(
    `${API}/address-books/:id`,
    guarded(async ({ params, request }) => {
      const book = db.addressBooks.find((b) => b.id === params.id);
      if (!book) return notFound("Address book");
      Object.assign(book, await bodyOf<{ name?: string; shared_with?: string[] }>(request));
      return HttpResponse.json(book);
    }),
  ),
  http.delete(
    `${API}/address-books/:id`,
    guarded(({ params }) => {
      const index = db.addressBooks.findIndex((b) => b.id === params.id);
      if (index < 0) return notFound("Address book");
      db.addressBooks.splice(index, 1);
      delete db.entries[String(params.id)];
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.get(
    `${API}/address-books/:id/entries`,
    guarded(({ params, request }) => {
      const entries = db.entries[String(params.id)];
      return entries ? page(entries, new URL(request.url)) : notFound("Address book");
    }),
  ),
  http.post(
    `${API}/address-books/:id/entries`,
    guarded(async ({ params, request }) => {
      const entries = db.entries[String(params.id)];
      if (!entries) return notFound("Address book");
      const body = await bodyOf<Omit<AddressBookEntry, "id" | "password_hint">>(request);
      const entry: AddressBookEntry = { ...body, id: nextId("en"), password_hint: null };
      entries.push(entry);
      return HttpResponse.json(entry, { status: 201 });
    }),
  ),
  http.patch(
    `${API}/address-books/:id/entries/:entryId`,
    guarded(async ({ params, request }) => {
      const entry = db.entries[String(params.id)]?.find((e) => e.id === params.entryId);
      if (!entry) return notFound("Entry");
      Object.assign(entry, await bodyOf<Partial<AddressBookEntry>>(request));
      return HttpResponse.json(entry);
    }),
  ),
  http.delete(
    `${API}/address-books/:id/entries/:entryId`,
    guarded(({ params }) => {
      const entries = db.entries[String(params.id)];
      const index = entries?.findIndex((e) => e.id === params.entryId) ?? -1;
      if (!entries || index < 0) return notFound("Entry");
      entries.splice(index, 1);
      return new HttpResponse(null, { status: 204 });
    }),
  ),

  // ---- policies --------------------------------------------------------------------------
  http.get(
    `${API}/policies/global`,
    guarded(() => HttpResponse.json(db.globalPolicy)),
  ),
  http.put(
    `${API}/policies/global`,
    guarded(async ({ request }, user) => {
      const policy = await readPolicy(request);
      db.globalPolicy = policy;
      recordAudit("policy_changed", { user_id: user.id }, { group_id: null, policy });
      return HttpResponse.json(policy);
    }),
  ),
  http.get(
    `${API}/policies/groups/:id`,
    guarded(({ params }) => {
      if (!db.groups.some((g) => g.id === params.id)) return notFound("Group");
      const policy = db.groupPolicies[String(params.id)];
      return policy
        ? HttpResponse.json(policy)
        : fail(404, "policy_not_set", "This group has no policy override");
    }),
  ),
  http.put(
    `${API}/policies/groups/:id`,
    guarded(async ({ params, request }, user) => {
      if (!db.groups.some((g) => g.id === params.id)) return notFound("Group");
      const groupId = String(params.id);
      const policy = await readPolicy(request);
      db.groupPolicies[groupId] = policy;
      recordAudit("policy_changed", { user_id: user.id }, { group_id: groupId, policy });
      return HttpResponse.json(policy);
    }),
  ),

  http.delete(
    `${API}/policies/groups/:id`,
    guarded(({ params }, user) => {
      const id = String(params.id);
      if (!db.groupPolicies[id]) return notFound("Policy");
      delete db.groupPolicies[id];
      recordAudit("policy_changed", { user_id: user.id }, { group_id: id, inherit_global: true });
      return new HttpResponse(null, { status: 204 });
    }),
  ),

  // ---- sessions & audit ----------------------------------------------------------------------
  http.get(
    `${API}/sessions`,
    guarded(({ request }) => {
      const url = new URL(request.url);
      const active = url.searchParams.get("active");
      const rows = db.sessions
        .filter((s: Session) => active === null || (active === "true") === !s.ended_at)
        .sort((a, b) => b.started_at.localeCompare(a.started_at));
      return page(rows, url);
    }),
  ),
  http.post(
    `${API}/sessions/:id/terminate`,
    guarded(({ params }, user) => {
      const session = db.sessions.find((s) => s.id === params.id);
      if (!session) return notFound("Session");
      session.ended_at = new Date().toISOString();
      recordAudit(
        "session_end",
        { user_id: user.id },
        { reason: "terminated_by_admin" },
        session.device_id,
      );
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.get(
    `${API}/audit`,
    guarded(({ request }) => {
      const url = new URL(request.url);
      return page(
        db.audit.filter((e) => matchesAudit(e, url.searchParams)),
        url,
      );
    }),
  ),
  http.get(
    `${API}/audit/export`,
    guarded(({ request }) => {
      const url = new URL(request.url);
      const rows = db.audit.filter((e) => matchesAudit(e, url.searchParams));
      const lines = rows.map((e) =>
        [
          e.id,
          e.at,
          e.type,
          e.actor.user_id ?? e.actor.device_id ?? e.actor.agent_token_id ?? "",
          e.device_id ?? "",
          e.detail,
        ]
          .map(csvCell)
          .join(","),
      );
      const csv = ["\uFEFFid,at,type,actor,device_id,detail", ...lines].join("\n");
      return new HttpResponse(csv, { headers: { "Content-Type": "text/csv; charset=utf-8" } });
    }),
  ),

  http.get(
    `${API}/login-logs`,
    guarded(({ request }) => {
      const url = new URL(request.url);
      return page(
        db.loginLogs.filter((entry) => matchesLoginLog(entry, url.searchParams)),
        url,
      );
    }),
  ),
  http.get(
    `${API}/login-logs/export`,
    guarded(({ request }) => {
      const rows = db.loginLogs.filter((entry) =>
        matchesLoginLog(entry, new URL(request.url).searchParams),
      );
      const lines = rows.map((e) =>
        [e.id, e.at, e.username, e.ip, e.user_agent, e.method, e.result, e.reason]
          .map((value) => csvCell(value ?? ""))
          .join(","),
      );
      // Like the server, the file opens with one BOM so spreadsheet apps read it as UTF-8.
      const csv = `\uFEFF${["id,at,username,ip,user_agent,method,result,reason", ...lines].join("\n")}`;
      return new HttpResponse(csv, { headers: { "Content-Type": "text/csv; charset=utf-8" } });
    }),
  ),

  // ---- webhooks, agent tokens, settings ------------------------------------------------------------
  http.get(
    `${API}/webhooks`,
    guarded(({ request }) =>
      page(
        db.webhooks.map(({ secret: _s, ...w }) => w),
        new URL(request.url),
      ),
    ),
  ),
  http.post(
    `${API}/webhooks`,
    guarded(async ({ request }) => {
      const body = await bodyOf<{ url: string; events: AuditType[]; secret?: string }>(request);
      const secret = body.secret || randomToken("whsec_", 40);
      const hook = { id: nextId("wh"), url: body.url, events: body.events };
      db.webhooks.push(hook);
      return HttpResponse.json({ ...hook, secret }, { status: 201 });
    }),
  ),
  http.delete(
    `${API}/webhooks/:id`,
    guarded(({ params }) => {
      const index = db.webhooks.findIndex((w) => w.id === params.id);
      if (index < 0) return notFound("Webhook");
      db.webhooks.splice(index, 1);
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.get(
    `${API}/agent-tokens`,
    guarded(({ request }) => page(db.agentTokens, new URL(request.url))),
  ),
  http.post(
    `${API}/agent-tokens`,
    guarded(async ({ request }) => {
      const body = await bodyOf<{
        name: string;
        scopes: Scope[];
        device_ids: string[];
        expires_at: string | null;
      }>(request);
      const record = {
        id: nextId("t"),
        name: body.name,
        scopes: body.scopes,
        device_ids: body.device_ids,
        expires_at: body.expires_at,
        created_at: new Date().toISOString(),
        last_used_at: null,
      };
      db.agentTokens.push(record);
      return HttpResponse.json({ ...record, token: randomToken("kdat_", 43) }, { status: 201 });
    }),
  ),
  http.delete(
    `${API}/agent-tokens/:id`,
    guarded(({ params }) => {
      const index = db.agentTokens.findIndex((t) => t.id === params.id);
      if (index < 0) return notFound("Agent token");
      db.agentTokens.splice(index, 1);
      return new HttpResponse(null, { status: 204 });
    }),
  ),
  http.get(
    `${API}/settings`,
    guarded(() => HttpResponse.json(db.settings)),
  ),
  http.put(
    `${API}/settings`,
    guarded(async ({ request }, user) => {
      db.settings = await bodyOf<typeof db.settings>(request);
      recordAudit("admin_action", { user_id: user.id }, { action: "settings.update" });
      return HttpResponse.json(db.settings);
    }),
  ),
];
