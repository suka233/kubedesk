import type {
  AddressBook,
  AddressBookEntry,
  AgentToken,
  AuditEvent,
  AuditType,
  Device,
  Group,
  NearbyPermissionKey,
  Policy,
  ServerInfo,
  ServerSettings,
  Session,
  User,
  Webhook,
} from "@kubedesk/api-client";
import type { LoginLogEntry } from "../app/access-api";
import { DEMO_ACCOUNT } from "./demo-account";

export const nearbyPermissionDefaults: Record<NearbyPermissionKey, boolean> = {
  cast_send: true,
  cast_receive: true,
  second_screen: true,
  kvm: true,
};

/** A user plus the secrets the real server would keep out of API responses. */
export interface MockUser extends User {
  password: string;
}

/** A sign-in code the browser has asked for and is polling. */
export interface MockQrLogin {
  pollToken: string;
  expiresAt: number;
  /** Set once a phone approved it; the next poll collects the session. */
  approvedUserId: string | null;
}

/** What the pretend server remembers about failed sign-ins, for the one pretend visitor. */
export interface MockLoginProtection {
  /** Failures since the last success. Three ask for an image; every fifth starts a cooldown. */
  failures: number;
  /** Images handed out, by ID, with the characters drawn in them. */
  captchas: Map<string, string>;
  /** End of the cooldown (epoch milliseconds), or null. */
  lockedUntil: number | null;
  /** How long the next cooldown lasts, in seconds. */
  lockSeconds: number;
}

export interface MockDb {
  needsAdmin: boolean;
  loginProtection: MockLoginProtection;
  /** Newest first, like the real log. */
  loginLogs: LoginLogEntry[];
  /** `qr` simulates a visit from outside the allowed networks. */
  adminLoginMode: "password" | "qr";
  /** Pending and approved sign-in codes by ID. */
  qrLogins: Map<string, MockQrLogin>;
  /** How long a code stays valid, in milliseconds. */
  qrTtlMs: number;
  /** How long a session from a scan lasts, in seconds. */
  scanTtlSeconds: number;
  users: MockUser[];
  devices: Device[];
  groups: Group[];
  addressBooks: AddressBook[];
  entries: Record<string, AddressBookEntry[]>;
  globalPolicy: Policy;
  groupPolicies: Record<string, Policy>;
  sessions: Session[];
  audit: AuditEvent[];
  webhooks: Webhook[];
  agentTokens: AgentToken[];
  settings: ServerSettings;
  serverInfo: ServerInfo;
  /** access token -> { userId, expiresAt (ms), scan: true for a session from a scan } */
  accessTokens: Map<string, { userId: string; expiresAt: number; scan?: true }>;
  /** refresh token -> userId */
  refreshTokens: Map<string, string>;
  counter: number;
}

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

const AGENTS = {
  chromeMac:
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
  safariPhone:
    "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
  firefoxWin: "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:128.0) Gecko/20100101 Firefox/128.0",
  desktop: "KubeDesk/0.1 (macOS)",
  mobile: "KubeDesk/0.1 (Android 15)",
  script: "python-requests/2.32.3",
} as const;

/** A believable few days of sign-ins, including an attempt to guess a password. */
function seedLoginLogs(now: number): LoginLogEntry[] {
  type Row = [
    minutesAgo: number,
    username: string | null,
    ip: string,
    agent: keyof typeof AGENTS,
    method: LoginLogEntry["method"],
    result: LoginLogEntry["result"],
    reason?: string,
  ];
  const home = "198.51.100.23";
  const office = "192.0.2.10";
  const away = "203.0.113.77";
  const rows: Row[] = [
    [4, "admin", home, "chromeMac", "totp", "success"],
    [6, "admin", home, "chromeMac", "password", "failure", "totp_required"],
    [11, "admin", away, "script", "password", "login_locked", "cooldown"],
    [12, "admin", away, "script", "password", "failure", "invalid_credentials"],
    [12, "admin", away, "script", "password", "failure", "invalid_credentials"],
    [13, "admin", away, "script", "password", "failure", "invalid_credentials"],
    [13, "admin", away, "script", "password", "captcha_required", "captcha_invalid"],
    [13, "admin", away, "script", "password", "captcha_required", "captcha_missing"],
    [13, "admin", away, "script", "password", "failure", "invalid_credentials"],
    [14, "root", away, "script", "password", "failure", "invalid_credentials"],
    [14, "administrator", away, "script", "password", "failure", "invalid_credentials"],
    [38, "mei.lin", office, "firefoxWin", "password", "success"],
    [55, "admin", home, "chromeMac", "qr", "qr_approved"],
    [57, "alex.k", office, "desktop", "password", "success"],
    [90, "admin", home, "mobile", "qr", "qr_denied", "rejected_by_user"],
    [180, "admin", home, "chromeMac", "totp", "totp_failed", "invalid_totp"],
    [181, "admin", home, "chromeMac", "password", "failure", "totp_required"],
    [260, "chen.wei", "198.51.100.88", "safariPhone", "totp", "success"],
    [300, "chen.wei", "198.51.100.88", "safariPhone", "password", "failure", "totp_required"],
    [420, "alex.k", office, "desktop", "refresh", "success"],
    [610, "mei.lin", office, "firefoxWin", "refresh", "failure", "invalid_refresh_token"],
    [900, "admin", home, "chromeMac", "totp", "success"],
    [901, "admin", home, "chromeMac", "password", "failure", "totp_required"],
    [1300, "reception", office, "desktop", "password", "failure", "invalid_credentials"],
    [1301, "reception", office, "desktop", "password", "success"],
    [1700, "ops@example.com", "198.51.100.150", "script", "external", "success"],
    [2100, "mei.lin", office, "firefoxWin", "password", "success"],
    [2900, "alex.k", "192.0.2.44", "mobile", "password", "success"],
    [3600, "admin", home, "chromeMac", "totp", "success"],
    [3601, "admin", home, "chromeMac", "password", "failure", "totp_required"],
    [4200, null, away, "script", "refresh", "failure", "invalid_refresh_token"],
  ];
  return rows.map(([minutesAgo, username, ip, agent, method, result, reason], index) => ({
    id: `l_${String(rows.length - index).padStart(4, "0")}`,
    at: new Date(now - minutesAgo * MINUTE).toISOString(),
    username,
    ip,
    user_agent: AGENTS[agent],
    method,
    result,
    reason: reason ?? null,
  }));
}

/** Deterministic pseudo-random numbers so every run (and every test) sees the same data. */
function rng(seed: number) {
  let a = seed;
  return () => {
    a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export function createDb(now = Date.now()): MockDb {
  const ago = (ms: number) => new Date(now - ms).toISOString();
  const rand = rng(20260);
  const pick = <T>(list: readonly T[]): T => list[Math.floor(rand() * list.length)] as T;

  const user = (
    n: number,
    username: string,
    display_name: string,
    role: User["role"],
    extra: Partial<MockUser> = {},
  ): MockUser => ({
    id: `u_${n}`,
    username,
    display_name,
    role,
    disabled: false,
    totp_enabled: false,
    created_at: ago((90 - n * 9) * DAY),
    last_login_at: ago(n * 3 * HOUR),
    password: DEMO_ACCOUNT.password,
    ...extra,
  });

  const users: MockUser[] = [
    user(1, DEMO_ACCOUNT.username, "Ada Admin", "admin", {
      totp_enabled: true,
      last_login_at: ago(12 * MINUTE),
    }),
    user(2, "mei.lin", "林梅", "admin"),
    user(3, "alex.k", "Alex Kowalski", "user"),
    user(4, "chen.wei", "陈伟", "user", { totp_enabled: true }),
    user(5, "sam.o", "Sam Okafor", "user", { disabled: true, last_login_at: ago(41 * DAY) }),
    user(6, "reception", "前台", "user", { last_login_at: null }),
  ];
  const byName = (name: string) => users.find((u) => u.username === name) as MockUser;
  const owner = (name: string | null) => (name ? { id: byName(name).id, username: name } : null);

  const groups: Group[] = [
    {
      id: "g_hq",
      name: "总部办公室",
      description: "Desks and meeting rooms at headquarters",
      device_count: 0,
    },
    {
      id: "g_eng",
      name: "Engineering",
      description: "Developer machines and build servers",
      device_count: 0,
    },
    {
      id: "g_wh",
      name: "仓库终端",
      description: "Shared warehouse tablets and scanners",
      device_count: 0,
    },
    {
      id: "g_field",
      name: "Field support",
      description: "Laptops used on customer sites",
      device_count: 0,
    },
  ];

  type Seed = [
    id: string,
    name: string,
    alias: string | null,
    platform: string,
    os: string,
    app: string,
    online: boolean,
    seenMin: number,
    ownerName: string | null,
    group: string | null,
    tags: string[],
    pendingApproval?: boolean,
  ];
  const seeds: Seed[] = [
    [
      "a48201937",
      "ACME-FRONTDESK-01",
      "前台电脑",
      "windows",
      "11 23H2",
      "0.1.4",
      true,
      0,
      "reception",
      "g_hq",
      ["front-desk"],
    ],
    [
      "a30771254",
      "ACME-FINANCE-LT",
      "财务部笔记本",
      "windows",
      "10.0.19045",
      "0.1.4",
      true,
      1,
      "chen.wei",
      "g_hq",
      ["finance", "laptop"],
    ],
    [
      "a77120364",
      "design-mbp-lin",
      "Mei's MacBook Pro",
      "macos",
      "15.1",
      "0.1.4",
      true,
      0,
      "mei.lin",
      "g_hq",
      ["design", "laptop"],
    ],
    [
      "a19004488",
      "build-linux-02",
      null,
      "linux",
      "Ubuntu 24.04",
      "0.1.4",
      true,
      0,
      null,
      "g_eng",
      ["ci", "server"],
    ],
    [
      "a19004502",
      "build-linux-03",
      null,
      "linux",
      "Ubuntu 24.04",
      "0.1.3",
      false,
      38,
      null,
      "g_eng",
      ["ci", "server"],
    ],
    [
      "a52660817",
      "alex-workstation",
      "Alex's desk",
      "windows",
      "11 23H2",
      "0.1.4",
      true,
      2,
      "alex.k",
      "g_eng",
      ["workstation"],
    ],
    [
      "a52660903",
      "lab-pi-cluster",
      "Lab rack",
      "linux",
      "Debian 12",
      "0.1.2",
      false,
      600,
      null,
      "g_eng",
      ["lab"],
    ],
    [
      "a88410055",
      "wh-scanner-a1",
      "Dock A scanner",
      "android",
      "13",
      "0.1.4",
      true,
      0,
      null,
      "g_wh",
      ["scanner"],
    ],
    [
      "a88410061",
      "wh-scanner-a2",
      "Dock A scanner 2",
      "android",
      "13",
      "0.1.4",
      false,
      95,
      null,
      "g_wh",
      ["scanner"],
    ],
    [
      "a88410077",
      "wh-tablet-b1",
      "Dock B tablet",
      "android",
      "14",
      "0.1.4",
      true,
      3,
      null,
      "g_wh",
      ["tablet"],
    ],
    [
      "a88410082",
      "wh-tablet-b2",
      null,
      "ios",
      "17.5",
      "0.1.3",
      false,
      1440,
      null,
      "g_wh",
      ["tablet"],
    ],
    [
      "a64019278",
      "field-laptop-07",
      "Customer visits #7",
      "windows",
      "11 22H2",
      "0.1.4",
      false,
      220,
      "chen.wei",
      "g_field",
      ["laptop", "field"],
    ],
    [
      "a64019333",
      "field-laptop-08",
      "Customer visits #8",
      "windows",
      "11 23H2",
      "0.1.4",
      true,
      5,
      "alex.k",
      "g_field",
      ["laptop", "field"],
    ],
    [
      "a64019410",
      "field-macbook-air",
      null,
      "macos",
      "14.6",
      "0.1.4",
      false,
      3000,
      "sam.o",
      "g_field",
      ["laptop"],
    ],
    [
      "a21930775",
      "meeting-room-mini",
      "会议室 Mac mini",
      "macos",
      "15.0",
      "0.1.4",
      true,
      0,
      null,
      "g_hq",
      ["meeting-room"],
    ],
    [
      "a21930781",
      "kiosk-lobby",
      "大堂展示屏",
      "linux",
      "Ubuntu 22.04",
      "0.1.3",
      true,
      1,
      null,
      null,
      ["kiosk"],
    ],
    [
      "a90117264",
      "home-nas-gateway",
      null,
      "linux",
      "Alpine 3.20",
      "0.1.4",
      false,
      7200,
      "mei.lin",
      null,
      ["home"],
    ],
    [
      "a90117290",
      "mei-iphone",
      null,
      "ios",
      "18.1",
      "0.1.4",
      false,
      480,
      "mei.lin",
      null,
      ["mobile"],
    ],
    [
      "a40552016",
      "qa-win-vm",
      "QA Windows VM",
      "windows",
      "10.0.22631",
      "0.1.4",
      true,
      0,
      null,
      "g_eng",
      ["qa", "vm"],
      true,
    ],
    [
      "a40552022",
      "qa-mac-vm",
      "QA macOS VM",
      "macos",
      "14.5",
      "0.1.2",
      false,
      130,
      null,
      "g_eng",
      ["qa", "vm"],
      true,
    ],
  ];

  const devices: Device[] = seeds.map(
    (
      [id, name, alias, platform, os, app, online, seenMin, ownerName, group, tags, pending],
      i,
    ) => ({
      id,
      name,
      alias,
      platform,
      os_version: os,
      app_version: app,
      fingerprint: Array.from({ length: 6 }, () =>
        Math.floor(rand() * 0x10000)
          .toString(16)
          .toUpperCase()
          .padStart(4, "0"),
      ).join("-"),
      online,
      pending_approval: pending ?? false,
      last_seen_at: ago(seenMin * MINUTE),
      owner: owner(ownerName),
      group_id: group,
      tags,
      created_at: ago((120 - i * 4) * DAY),
    }),
  );

  // Sessions: a few live, plenty of history.
  const controllers = [
    { user: { id: "u_1", username: "admin" } },
    { user: { id: "u_2", username: "mei.lin" } },
    { user: { id: "u_3", username: "alex.k" } },
    { user: { id: "u_4", username: "chen.wei" } },
    { device_id: "a77120364" },
    { device_id: "a52660817" },
  ];
  const online = devices.filter((d) => d.online);
  const sessions: Session[] = [];
  const liveIds = [0, 2, 4, 6, 8]
    .map((i) => online[i]?.id)
    .filter((id): id is string => Boolean(id));
  liveIds.forEach((deviceId, i) => {
    sessions.push({
      id: `s_live_${i + 1}`,
      controller: pick(controllers),
      device_id: deviceId,
      path: i % 3 === 2 ? "relay" : "direct",
      started_at: ago((7 + i * 23) * MINUTE),
      ended_at: null,
      bytes: Math.floor((8 + rand() * 600) * 1024 * 1024),
    });
  });
  for (let i = 0; i < 34; i++) {
    const start = now - (20 + i * 190 + rand() * 120) * MINUTE;
    const length = (4 + rand() * 80) * MINUTE;
    sessions.push({
      id: `s_${String(i + 1).padStart(3, "0")}`,
      controller: pick(controllers),
      device_id: (pick(devices) as Device).id,
      path: rand() > 0.28 ? "direct" : "relay",
      started_at: new Date(start).toISOString(),
      ended_at: new Date(start + length).toISOString(),
      bytes: Math.floor((1 + rand() * 2400) * 1024 * 1024),
    });
  }

  // Audit trail derived from the same cast of characters.
  const audit: AuditEvent[] = [];
  const addAudit = (
    at: number,
    type: AuditType,
    actor: AuditEvent["actor"],
    detail: Record<string, unknown>,
    deviceId?: string,
  ) => {
    audit.push({
      id: `e_${String(audit.length + 1).padStart(4, "0")}`,
      at: new Date(at).toISOString(),
      type,
      actor,
      ...(deviceId ? { device_id: deviceId } : {}),
      detail,
    });
  };
  const ip = () => `192.0.2.${10 + Math.floor(rand() * 200)}`;
  for (let i = 0; i < 140; i++) {
    const at = now - (4 + i * 71 + rand() * 40) * MINUTE;
    const roll = rand();
    const device = pick(devices);
    const person = pick(users.filter((u) => !u.disabled));
    if (roll < 0.2) {
      addAudit(
        at,
        "login",
        { user_id: person.id },
        { username: person.username, ip: ip(), method: "password" },
      );
    } else if (roll < 0.28) {
      addAudit(
        at,
        "login_failed",
        {},
        { username: pick(["admin", "root", "alex.k", "guest"]), ip: ip(), reason: "bad_password" },
      );
    } else if (roll < 0.52) {
      addAudit(
        at,
        "session_start",
        pick([{ user_id: person.id }, { device_id: "a77120364" }]),
        { path: rand() > 0.3 ? "direct" : "relay" },
        device.id,
      );
    } else if (roll < 0.76) {
      addAudit(
        at,
        "session_end",
        pick([{ user_id: person.id }, { device_id: "a52660817" }]),
        { duration_seconds: Math.floor(120 + rand() * 4000), bytes: Math.floor(rand() * 9e8) },
        device.id,
      );
    } else if (roll < 0.84) {
      addAudit(
        at,
        "file_transfer",
        { user_id: person.id },
        {
          direction: pick(["upload", "download"]),
          name: pick(["report-q3.xlsx", "build.log", "invoice-1042.pdf", "photos.zip"]),
          bytes: Math.floor(rand() * 4e7),
        },
        device.id,
      );
    } else if (roll < 0.89) {
      addAudit(
        at,
        "device_registered",
        { device_id: device.id },
        { platform: device.platform, app_version: device.app_version },
        device.id,
      );
    } else if (roll < 0.92) {
      addAudit(
        at,
        "id_conflict",
        { device_id: device.id },
        { reason: "fingerprint_mismatch", remote_ip: ip() },
        device.id,
      );
    } else if (roll < 0.95) {
      addAudit(
        at,
        "policy_changed",
        { user_id: "u_1" },
        {
          scope: pick(["global", "g_eng", "g_wh"]),
          changed: pick([
            ["permissions.terminal"],
            ["require_approval"],
            ["idle_disconnect_minutes", "recording"],
          ]),
        },
      );
    } else if (roll < 0.98) {
      addAudit(
        at,
        "agent_action",
        { agent_token_id: "t_1" },
        { action: pick(["list_devices", "create_session", "read_presence"]) },
        device.id,
      );
    } else {
      addAudit(
        at,
        "admin_action",
        { user_id: pick(["u_1", "u_2"]) },
        { action: pick(["device.disconnect", "device.unbind", "user.disable"]), target: device.id },
        device.id,
      );
    }
  }
  // Like the real server, record a start event (carrying the session ID) for each live session.
  for (const session of sessions) {
    if (session.ended_at) continue;
    const { user, device_id } = session.controller;
    addAudit(
      new Date(session.started_at).getTime(),
      "session_start",
      user ? { user_id: user.id } : { device_id: device_id as string },
      { session_id: session.id, path: session.path },
      session.device_id,
    );
  }
  audit.sort((a, b) => b.at.localeCompare(a.at));
  audit.forEach((event, i) => {
    event.id = `e_${String(audit.length - i).padStart(4, "0")}`;
  });

  const permissions = {
    view: true,
    input: true,
    clipboard: true,
    file: true,
    audio: true,
    voice: false,
    camera: false,
    terminal: false,
    tunnel: false,
    restart: true,
    agent: false,
    ...nearbyPermissionDefaults,
  };
  const globalPolicy: Policy = {
    allow_password_auth: true,
    require_approval: false,
    allow_unattended: true,
    fraud_warnings: true,
    permissions,
    idle_disconnect_minutes: 0,
    recording: "off",
  };

  return {
    needsAdmin: false,
    loginProtection: { failures: 0, captchas: new Map(), lockedUntil: null, lockSeconds: 60 },
    loginLogs: seedLoginLogs(now),
    adminLoginMode: "password",
    qrLogins: new Map(),
    qrTtlMs: 120_000,
    scanTtlSeconds: 1800,
    users,
    devices,
    groups,
    addressBooks: [
      { id: "ab_1", name: "My devices", shared_with: [] },
      { id: "ab_2", name: "Support team", shared_with: ["u_2", "u_3", "u_4"] },
    ],
    entries: {
      ab_1: [
        {
          id: "en_1",
          device_id: "a77120364",
          alias: "Design MacBook",
          tags: ["design"],
          note: "Primary machine for brand work.",
          password_hint: null,
        },
        {
          id: "en_2",
          device_id: "a21930775",
          alias: "Meeting room",
          tags: ["office"],
          note: "",
          password_hint: null,
        },
        {
          id: "en_3",
          device_id: "a90117264",
          alias: "Home gateway",
          tags: ["home"],
          note: "Reboots on Sundays.",
          password_hint: null,
        },
      ],
      ab_2: [
        {
          id: "en_4",
          device_id: "a64019333",
          alias: "Field laptop 8",
          tags: ["field"],
          note: "Loaner, return by Friday.",
          password_hint: null,
        },
        {
          id: "en_5",
          device_id: "a30771254",
          alias: "Finance laptop",
          tags: ["finance"],
          note: "Ask before connecting.",
          password_hint: null,
        },
      ],
    },
    globalPolicy,
    groupPolicies: {
      g_eng: {
        ...globalPolicy,
        permissions: { ...permissions, terminal: true, tunnel: true, agent: true },
        recording: "ask",
      },
      g_wh: {
        ...globalPolicy,
        require_approval: true,
        allow_unattended: false,
        permissions: { ...permissions, file: false, clipboard: false },
        idle_disconnect_minutes: 15,
      },
    },
    sessions,
    audit,
    webhooks: [
      {
        id: "wh_1",
        url: "https://hooks.example.com/kubedesk/ops",
        events: ["session_start", "session_end", "login_failed"],
      },
      {
        id: "wh_2",
        url: "https://hooks.example.com/kubedesk/inventory",
        events: ["device_registered", "id_conflict"],
      },
    ],
    agentTokens: [
      {
        id: "t_1",
        name: "CI automation",
        scopes: ["devices:read", "sessions:create"],
        device_ids: ["a19004488", "a19004502", "a40552016"],
        expires_at: new Date(now + 60 * DAY).toISOString(),
        created_at: ago(30 * DAY),
        last_used_at: ago(2 * HOUR),
      },
      {
        id: "t_2",
        name: "Inventory sync",
        scopes: ["devices:read", "audit:read"],
        device_ids: [],
        expires_at: null,
        created_at: ago(70 * DAY),
        last_used_at: ago(3 * DAY),
      },
      {
        id: "t_3",
        name: "Old pilot (expired)",
        scopes: ["devices:read"],
        device_ids: [],
        expires_at: ago(5 * DAY),
        created_at: ago(120 * DAY),
        last_used_at: null,
      },
    ],
    settings: {
      server_name: "Example HQ",
      public_url: "https://desk.example.com",
      relay_bandwidth_kbps: 8192,
      registration_mode: "approval",
      trusted_issuers: [
        {
          issuer: "https://id.example.com",
          jwks_url: "https://id.example.com/.well-known/jwks.json",
        },
      ],
    },
    serverInfo: {
      version: "0.1.0",
      server_key: "MCowBQYDK2VwAyEAq3k2n5Zl0y7H1x9u4Pj8Wd6c2VtRb0Fh3sGmN1aYeXo=",
      fingerprint:
        "SHA256:4F:A2:91:0C:7B:E3:5D:18:C6:2A:9E:D4:73:B0:1F:68:AA:35:CE:82:11:F7:4B:90:6D:23:5E:B9:0A:C1:77:3C",
    },
    accessTokens: new Map(),
    refreshTokens: new Map(),
    counter: 100,
  };
}

/** The live mock database. Tests call `resetDb()` between cases. */
export let db: MockDb = createDb();

export function resetDb(next: MockDb = createDb()) {
  db = next;
}
