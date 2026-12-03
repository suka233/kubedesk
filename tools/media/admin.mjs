import { createHmac } from "node:crypto";
import { readFileSync } from "node:fs";
import { mkdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { chromium } from "playwright";

const config = JSON.parse(readFileSync(0, "utf8"));
const { origin, locale, captures, username, password, totpKey, output, epoch, devices, active } = config;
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
} : {
  online: "Online", offline: "Offline", endSession: "End session", approve: "Approve",
  policy: "Scam warnings", sessionStart: "Session started", registration: "Device registered", signIn: "Sign-in",
  banner: "Two-step verification is off", connect: "Connect to a device",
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

async function screenshot(page, name, folder, theme) {
  const [path, ready] = pages[name];
  await page.goto(`${origin}${path}`);
  await ready(page);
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
  await page.screenshot({ path: join(folder, `${name}.png`), animations: "disabled" });
}

const browser = await chromium.launch({ headless: true });
try {
  let storageState;
  const themes = Object.entries(captures);
  const approvalTheme = themes.findLast(([, scenes]) => Object.values(scenes).flat().includes("pending-approval"))?.[0];
  for (const [theme, scenes] of themes) {
    const context = await browser.newContext({
      locale: locale === "zh" ? "zh-CN" : "en-US",
      colorScheme: theme,
      timezoneId: "UTC",
      reducedMotion: "reduce",
      serviceWorkers: "block",
      viewport: { width: 1440, height: 900 },
      deviceScaleFactor: 1,
      storageState,
    });
    try {
      await context.route("**/*", routeLocal);
      await context.routeWebSocket((url) => url.host !== new URL(origin).host, (socket) => socket.close());
      await context.addInitScript(({ locale, theme }) => {
        localStorage.setItem("kd.admin.locale", locale);
        localStorage.setItem("kd.admin.theme", theme);
        localStorage.setItem("kd.web.locale", locale);
        localStorage.setItem("kd.web.theme", theme);
      }, { locale, theme });

      const page = await context.newPage();
      await page.clock.setFixedTime(new Date(epoch + 2 * 60 * 60_000));
      if (!storageState && Object.values(scenes).flat().some((name) => name !== "connect")) {
        await login(page);
        storageState = await context.storageState();
      }
      for (const [scene, names] of Object.entries(scenes)) {
        const folder = join(output, scene, `${locale}-${theme}`);
        await mkdir(folder, { recursive: true });
        for (const name of names) await screenshot(page, name, folder, theme);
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
