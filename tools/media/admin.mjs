import { createHmac } from "node:crypto";
import { readFileSync } from "node:fs";
import { mkdir, readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { chromium } from "playwright";

const config = JSON.parse(readFileSync(0, "utf8"));
const { origin, locale, captures, qrMode, server, username, password, totpKey, output, epoch, devices, active } = config;
const font = await readFile(config.font);
const demoDate = new Date(epoch).toISOString().slice(0, 10);
const pending = devices.find(({ platform }) => platform === "linux");
const windows = devices.find(({ platform }) => platform === "windows");
const statuses = new Map(devices.map(({ id, online }) => [id, online]));
const approvalPath = `/admin/devices?${new URLSearchParams({ approval: "pending", id: pending.id })}`;
const text = locale === "zh" ? {
  online: "在线", offline: "离线", endSession: "结束会话", approve: "批准",
  policy: "防诈骗提醒", sessionStart: "会话开始", registration: "设备注册", signIn: "登录",
  banner: "尚未开启两步验证", connect: "连接远程设备",
  qrCode: "登录二维码", qrRemaining: /^二维码剩余 [0-2]:[0-5]\d$/, qrApproved: "已批准，正在进入后台…",
  scanSession: /^扫码会话 · 剩余 /,
} : {
  online: "Online", offline: "Offline", endSession: "End session", approve: "Approve",
  policy: "Scam warnings", sessionStart: "Session started", registration: "Device registered", signIn: "Sign-in",
  banner: "Two-step verification is off", connect: "Connect to a device",
  qrCode: "Sign-in QR code", qrRemaining: /^Code expires in [0-2]:[0-5]\d$/, qrApproved: "Approved. Opening the console…",
  scanSession: /^Scan session · /,
};

function totp() {
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30_000)));
  const digest = createHmac("sha1", Buffer.from(totpKey, "hex")).update(counter).digest();
  const value = digest.readUInt32BE(digest[19] & 15) & 0x7fffffff;
  return String(value % 1_000_000).padStart(6, "0");
}

function setPresence(device) {
  if (statuses.has(device.id)) device.online = statuses.get(device.id);
}

async function routeLocal(route) {
  const request = route.request();
  const url = new URL(request.url());
  if (url.origin !== origin) return route.abort();
  if (url.pathname === "/media-font") {
    return route.fulfill({ body: font, contentType: "application/octet-stream" });
  }
  const deviceList = url.pathname === "/api/v1/devices";
  const deviceDetail = /^\/api\/v1\/devices\/[^/]+$/.test(url.pathname);
  const activeList = url.pathname === "/api/v1/sessions" &&
    url.searchParams.get("active") === "true" && !url.searchParams.has("cursor");
  if (request.method() !== "GET" || !(deviceList || deviceDetail || activeList)) {
    return route.continue();
  }
  const response = await route.fetch({ maxRedirects: 0 });
  if (!response.ok()) return route.fulfill({ response });
  const body = await response.json();
  if (deviceList) body.items.forEach(setPresence);
  if (deviceDetail) setPresence(body);
  if (activeList) body.items.push(...active);
  return route.fulfill({ response, json: body });
}

async function login(page) {
  await page.goto(`${origin}/admin/login`);
  await page.locator('input[name="username"]').fill(username);
  await page.locator('input[name="password"]').fill(password);
  const submit = page.locator('button[type="submit"]');
  await submit.click();
  const field = page.locator('input[name="totp"]');
  await field.waitFor();
  await field.fill(totp());
  await page.waitForURL((url) => !url.pathname.endsWith("/login"));
}

async function approvalButton(page) {
  const dialog = page.getByRole("dialog", { name: pending[locale] });
  const button = dialog.getByRole("button", { name: text.approve, exact: true });
  await button.waitFor();
  return button;
}

const pages = {
  devices: ["/admin/devices", async (page) => {
    const table = page.getByRole("table");
    for (const device of devices) {
      const row = table.getByRole("row").filter({ hasText: device.id });
      await row.getByText(device[locale], { exact: true }).waitFor();
      await row.getByText(device.online ? text.online : text.offline, { exact: true }).first().waitFor();
    }
  }],
  sessions: ["/admin/sessions?tab=history", async (page) => {
    const table = page.getByRole("table");
    for (const device of devices.filter(({ platform }) => ["macos", "windows"].includes(platform))) {
      await table.getByText(device[locale], { exact: true }).first().waitFor();
    }
  }],
  "sessions-active": ["/admin/sessions", async (page) => {
    const table = page.getByRole("table");
    await table.getByText(windows[locale], { exact: true }).waitFor();
    await table.getByRole("button", { name: text.endSession, exact: true }).waitFor();
  }],
  "pending-approval": [approvalPath, approvalButton],
  policies: ["/admin/policies", (page) => page.getByText(text.policy, { exact: true }).waitFor()],
  audit: [`/admin/audit?from=${demoDate}&to=${demoDate}`, async (page) => {
    const table = page.getByRole("table");
    await table.getByText(text.registration, { exact: true }).waitFor();
    await table.getByText(text.sessionStart, { exact: true }).first().waitFor();
    if (await table.getByText(text.signIn, { exact: true }).count()) {
      throw new Error("The audit screenshot contains a capture login event.");
    }
  }],
  connect: ["/web/", async (page) => {
    await page.getByRole("heading", { name: text.connect, exact: true }).waitFor();
    const field = page.locator('input[name="device"]');
    await field.fill(windows.id);
    await field.blur();
    await page.locator('button[type="submit"]:enabled').waitFor();
  }],
};

async function screenshot(page, path, theme) {
  const html = page.locator("html");
  if (await html.getAttribute("lang") !== (locale === "zh" ? "zh-CN" : "en") ||
      await html.getAttribute("data-theme") !== theme) {
    throw new Error(`The page did not apply ${locale}-${theme}.`);
  }
  if (await page.getByText(text.banner, { exact: true }).count()) {
    throw new Error("The demo administrator must have two-step verification enabled.");
  }
  await page.addStyleTag({ content: `
    @font-face { font-family: MediaDemo; src: url("/media-font"); font-display: block; }
    :root, body, .font-mono { font-family: MediaDemo, sans-serif !important; }
  ` });
  await page.evaluate(async () => {
    const faces = await document.fonts.load("16px MediaDemo", "林悦 Mia Chen");
    if (!faces.length) throw new Error("The page could not load KD_MEDIA_FONT.");
    await document.fonts.ready;
  });
  await mkdir(dirname(path), { recursive: true });
  await page.screenshot({ path, animations: "disabled" });
}

async function openLogin(page, mode) {
  const redirect = mode === "qr" ? "?redirect=%2Fdevices" : "";
  const [response] = await Promise.all([
    page.waitForResponse(`${origin}/api/v1/auth/admin-login-mode`),
    page.goto(`${origin}/admin/login${redirect}`),
  ]);
  if (!response.ok() || (await response.json()).mode !== mode) {
    throw new Error(`The demo server did not select ${mode} sign-in.`);
  }
}

let approverToken;
async function approveQr(id) {
  if (!approverToken) {
    const response = await fetch(`${origin}/api/v1/auth/login`, {
      method: "POST", redirect: "error", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ username, password, totp: totp() }),
    });
    if (!response.ok) throw new Error(`QR approver sign-in failed with HTTP ${response.status}.`);
    approverToken = (await response.json()).access_token;
  }
  const response = await fetch(`${origin}/api/v1/auth/qr/${encodeURIComponent(id)}/approve`, {
    method: "POST", redirect: "error",
    headers: { Authorization: `Bearer ${approverToken}`, "Content-Type": "application/json" },
    body: JSON.stringify({ approve: true }),
  });
  if (response.status !== 204) throw new Error(`QR approval failed with HTTP ${response.status}.`);
}

async function holdNavigation(page) {
  // Keep the app's approval view visible until it has been captured, then resume its navigation.
  return page.evaluateHandle(() => {
    let resume;
    const gate = new Promise((resolve) => { resume = resolve; });
    const unblock = window.__TSR_ROUTER__.history.block({ blockerFn: () => gate, enableBeforeUnload: false });
    return () => {
      unblock();
      resume(false);
    };
  });
}

async function captureQr(page, shots, theme) {
  const save = async (name) => {
    for (const shot of shots.filter((shot) => shot.name === name)) {
      await screenshot(page, shot.path, theme);
    }
  };
  const [response] = await Promise.all([
    page.waitForResponse(`${origin}/api/v1/auth/qr/start?admin=true`),
    openLogin(page, "qr"),
  ]);
  if (!response.ok()) throw new Error(`QR challenge failed with HTTP ${response.status()}.`);
  const challenge = await response.json();
  const payload = new URL(challenge.qr_payload);
  if (payload.protocol !== "kubedesk:" || payload.host !== "login" ||
      payload.searchParams.get("server") !== `https://${server}` || payload.searchParams.get("admin") !== "true") {
    throw new Error("The QR challenge does not refer to the demonstration server.");
  }
  await page.getByRole("img", { name: text.qrCode, exact: true }).waitFor();
  await page.getByText(text.qrRemaining).waitFor();
  if (await page.locator('input[name="password"]').count()) {
    throw new Error("QR sign-in displayed a password field.");
  }
  await save("login-qr");
  const showApproval = shots.some(({ name }) => name === "login-qr-approved");
  if (!showApproval && !shots.some(({ name }) => name === "login-qr-devices")) return;

  const navigation = showApproval ? await holdNavigation(page) : null;
  const pollUrl = `${origin}/api/v1/auth/qr/${encodeURIComponent(challenge.qr_id)}`;
  try {
    const [grant] = await Promise.all([
      page.waitForResponse(async (response) => response.url() === pollUrl && response.ok() &&
        (await response.json()).status === "approved"),
      approveQr(challenge.qr_id),
    ]);
    if ((await grant.json()).tokens.expires_in !== 1800) {
      throw new Error("The server did not grant a 30-minute scan session.");
    }
    if (showApproval) {
      await page.getByText(text.qrApproved, { exact: true }).waitFor();
      await save("login-qr-approved");
    }
  } finally {
    if (navigation) {
      await navigation.evaluate((resume) => resume());
      await navigation.dispose();
    }
  }
  await page.waitForURL(`${origin}/admin/devices`);
  await pages.devices[1](page);
  await page.getByText(text.scanSession).waitFor();
  await save("login-qr-devices");
}

async function newContext(browser, theme, deviceScaleFactor, storageState) {
  const context = await browser.newContext({
    locale: locale === "zh" ? "zh-CN" : "en-US",
    colorScheme: theme,
    timezoneId: "UTC",
    reducedMotion: "reduce",
    serviceWorkers: "block",
    viewport: { width: 1440, height: 900 },
    deviceScaleFactor,
    storageState,
  });
  await context.route("**/*", routeLocal);
  await context.routeWebSocket((url) => url.host !== new URL(origin).host, (socket) => socket.close());
  await context.addInitScript(({ locale, theme }) => {
    localStorage.setItem("kd.admin.locale", locale);
    localStorage.setItem("kd.admin.theme", theme);
    localStorage.setItem("kd.web.locale", locale);
    localStorage.setItem("kd.web.theme", theme);
  }, { locale, theme });
  return context;
}

const browser = await chromium.launch({ headless: true });
try {
  let storageState;
  const themes = Object.entries(captures);
  const approvalTheme = themes.findLast(([, scenes]) => Object.values(scenes).flat().includes("pending-approval"))?.[0];
  for (const [theme, scenes] of themes) {
    const shots = Object.entries(scenes).flatMap(([scene, names]) => names.map((name) => ({
      name, path: join(output, scene, `${locale}-${theme}`, `${name}.png`),
    })));
    const passwordShots = shots.filter(({ name }) => name === "login-password");
    if (qrMode || passwordShots.length) {
      const context = await newContext(browser, theme, 3);
      try {
        const page = await context.newPage();
        if (qrMode) {
          await captureQr(page, shots, theme);
        } else {
          await openLogin(page, "password");
          await page.locator('input[name="password"]').waitFor();
          for (const shot of passwordShots) await screenshot(page, shot.path, theme);
        }
      } finally {
        await context.close();
      }
    }
    const standardShots = shots.filter(({ name }) => name !== "login-password");
    if (qrMode || !standardShots.length) continue;
    const context = await newContext(browser, theme, 1, storageState);
    try {
      const page = await context.newPage();
      await page.clock.setFixedTime(new Date(epoch + 2 * 60 * 60_000));
      if (!storageState && standardShots.some(({ name }) => name !== "connect")) {
        await login(page);
        storageState = await context.storageState();
      }
      for (const { name, path } of standardShots) {
        const [route, ready] = pages[name];
        await page.goto(`${origin}${route}`);
        await ready(page);
        await screenshot(page, path, theme);
      }
      if (theme === approvalTheme) {
        await page.goto(`${origin}${approvalPath}`);
        const button = await approvalButton(page);
        const [response] = await Promise.all([
          page.waitForResponse((response) => response.url() === `${origin}/api/v1/devices/${pending.id}/approve`),
          button.click(),
        ]);
        if (!response.ok()) throw new Error(`Device approval failed with HTTP ${response.status()}.`);
        await button.waitFor({ state: "hidden" });
      }
    } finally {
      await context.close();
    }
  }
} finally {
  await browser.close();
}
