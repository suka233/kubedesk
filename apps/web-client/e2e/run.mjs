// Browser check of the web client against real loopback services: a throw-away server, a synthetic
// headless device and the production build. Pages are driven through `bsk` in its background
// Agent Window, and screenshots are written to KD_E2E_REPORT_DIR.
//
//   pnpm --filter @kubedesk/web-client build:app
//   KD_BIN_DIR=<dir with kubedesk and kubedesk-server> node apps/web-client/e2e/run.mjs
//
// Each live session is kept short on purpose: the check only needs a few seconds of video.
import { mkdirSync, writeFileSync } from "node:fs";
import { networkInterfaces, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { Bsk, ExtensionFrameError } from "./bsk.mjs";
import { delay, startStack, TEST_ACCOUNT, TEST_DEVICE_ID, TEST_DEVICE_PASSWORD } from "./stack.mjs";

const report = resolve(
  process.env.KD_E2E_REPORT_DIR ?? join(tmpdir(), `web-client-e2e-${process.pid}`),
);
mkdirSync(report, { recursive: true });
const shot = (name) => join(report, `${name}.png`);
const results = [];
const check = (name, ok, detail = "") => {
  results.push({ name, ok, detail });
  console.log(`${ok ? "pass" : "FAIL"}  ${name}${detail ? `  (${detail})` : ""}`);
  if (!ok) process.exitCode = 1;
};

/** A finding that does not fail the run: it concerns something outside this app. */
const warn = (name, detail) => {
  results.push({ name, ok: null, detail });
  console.log(`warn  ${name}  (${detail})`);
};

const LABELS = {
  en: {
    show: "Show controls",
    info: "Connection details",
    quality: "Quality",
    viewOnly: "View only",
    cad: "Send Ctrl+Alt+Del",
    disconnect: "Disconnect",
    keyboardIdle: "Click the screen to control it",
    release: "Release keyboard",
  },
  zh: {
    show: "显示控制栏",
    info: "连接详情",
    quality: "画质",
    viewOnly: "仅查看",
    cad: "发送 Ctrl+Alt+Del",
    disconnect: "断开连接",
    keyboardIdle: "点击画面开始控制",
    release: "释放键盘",
  },
};

function lanAddress() {
  for (const list of Object.values(networkInterfaces())) {
    for (const item of list ?? []) {
      if (item.family === "IPv4" && !item.internal) return item.address;
    }
  }
  return undefined;
}

const stack = await startStack({ logDir: join(report, "logs"), vite: true });
const b = new Bsk({ scope: `web-client-e2e-${process.pid}` });
let lang = "en";
const L = () => LABELS[lang];
const page = (path = "") => `${stack.viteOrigin}/web/${path}`;

/**
 * Applies language and theme, then loads the connect page. By default it starts in a new window:
 * page-translation extensions in the test browser tend to attach a frame the debugger cannot read
 * after a while, and a fresh window keeps each scenario clear of that.
 */
async function open({ language = "en", theme = "light", base = page(), fresh = true } = {}) {
  lang = language;
  if (fresh) await b.restart();
  await b.navigate(base);
  await b.peek(
    `localStorage.setItem("kd.web.locale", ${JSON.stringify(language)}); localStorage.setItem("kd.web.theme", ${JSON.stringify(theme)}); true`,
  );
  await b.navigate(base);
  await b.waitFor("input[name=device]");
}

/** Starts a new window that emulates `device`; the next `open({ fresh: false })` loads the page. */
async function emulated(device) {
  await b.restart();
  await b.navigate(page());
  await b.emulate(device);
}

async function submit(id, password) {
  await b.fill("input[name=device]", id);
  await b.setValue("input[name=device-password]", password);
  await b.click("button[type=submit]");
}

/** Waits until the canvas shows decoded video (the SDK resizes it to the frame size). */
async function waitForVideo(timeout = 20_000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const { value } = await b.peek(
      `(() => { const c = document.querySelector("canvas"); return !!c && (c.width !== 300 || c.height !== 150); })()`,
    );
    if (value === true) return;
    await delay(250);
  }
  throw new Error("No video frame was drawn");
}

async function toolbar() {
  if (!(await b.exists("[role=toolbar]"))) {
    await b.click(`button[aria-label="${L().show}"]`);
    await b.waitFor("[role=toolbar]", 5000);
  }
}
/** Presses a toolbar button. The bar folds itself away after a few idle seconds, so retry once. */
const press = async (label) => {
  for (let attempt = 0; ; attempt++) {
    await toolbar();
    try {
      await b.click(`[role=toolbar] button[aria-label="${label}"]`);
      return;
    } catch (error) {
      // "Nothing was sent": the button was gone by the time of the click, so trying again is safe.
      if (attempt >= 2 || !/selector_not_found/.test(String(error.stdout ?? error.message)))
        throw error;
    }
  }
};

/** Ends the session; returns true when the connect page was seen afterwards. */
async function disconnect() {
  await press(L().disconnect);
  try {
    await b.waitFor("input[name=device]", 15_000);
    return true;
  } catch (error) {
    if (!(error instanceof ExtensionFrameError)) throw error;
    // The window can no longer be read; carry on in a fresh one.
    await b.restart();
    return false;
  }
}

async function frameStats() {
  const { value } = await b.peek(
    `(() => { const c = document.querySelector("canvas"); const ctx = c.getContext("2d"); const d = ctx.getImageData(0, 0, c.width, c.height).data; let lit = 0; for (let i = 0; i < d.length; i += 4) if (d[i] + d[i+1] + d[i+2] > 60) lit++; return { width: c.width, height: c.height, lit }; })()`,
  );
  return value;
}

try {
  check("bsk reports a connected extension", Boolean(await b.doctor()));
  await b.start();

  // 1. Connect page, light and dark, Chinese and English.
  await open({ language: "zh", theme: "light" });
  await b.screenshot(shot("01-connect-light-zh"));
  await open({ language: "en", theme: "dark" });
  await b.screenshot(shot("02-connect-dark-en"));
  const disabled = await b.peek(`document.querySelector("button[type=submit]").disabled`);
  check("Connect stays disabled until a device ID is typed", disabled.value === true);

  // 2. Wrong password: the first connection still asks for the code, then fails.
  await open({ language: "zh", theme: "light" });
  await submit(TEST_DEVICE_ID, "not the password");
  await b.waitFor("[role=dialog]", 20_000);
  await b.click("[role=dialog] button:last-child");
  await b.waitFor("[role=alert]", 20_000);
  await b.screenshot(shot("03-error-wrong-password-light-zh"));
  const wrong = await b.text("[role=alert]");
  check("a wrong password is explained", /口令不正确/.test(wrong ?? ""), wrong?.slice(0, 40));

  // 3. First connection: security-code dialog, then the session.
  await open({ language: "en", theme: "light" });
  await submit(TEST_DEVICE_ID, TEST_DEVICE_PASSWORD);
  await b.waitFor("[role=dialog]", 20_000);
  await b.screenshot(shot("04-verify-device-light-en"));
  const dialogText = await b.text("[role=dialog]");
  check(
    "the dialog shows a six-digit code and a key fingerprint",
    /\d{3} \d{3}/.test(dialogText ?? "") && /[A-Z2-7]{4}-[A-Z2-7]{4}/.test(dialogText ?? ""),
  );
  await b.click("[role=dialog] button:last-child");
  await waitForVideo();
  await delay(1500);
  const stats = await frameStats();
  check("the canvas shows decoded video", stats.lit > 100, JSON.stringify(stats));
  await b.screenshot(shot("05-session-light-en"));
  await press(L().info);
  await delay(300);
  await b.screenshot(shot("06-session-info-light-en"));
  const info = await b.text("#root");
  check(
    "the details panel lists the path, round trip and security code",
    /Encrypted relay/.test(info ?? "") &&
      /Round trip/.test(info ?? "") &&
      /Security code/.test(info ?? ""),
  );
  if (await disconnect()) {
    const recent = (await b.text("section[aria-labelledby=recent-title]")) ?? "";
    check(
      "Disconnect returns to the connect page with the device remembered",
      /device-web/.test(recent),
      recent.slice(0, 80),
    );
  } else {
    console.log(
      "skip  Disconnect page check (an extension frame blocked reading the page; covered by component tests)",
    );
  }

  // 4. Known device in dark Chinese: capture, quality, Ctrl+Alt+Del, view only.
  await open({ language: "zh", theme: "dark" });
  await submit(TEST_DEVICE_ID, TEST_DEVICE_PASSWORD);
  await waitForVideo();
  await b.click("canvas");
  await delay(300);
  const captured = await b.peek(
    `({ ring: document.querySelector("[data-captured]")?.dataset.captured, hint: document.querySelector("[data-testid=keyboard-hint]")?.textContent, active: document.activeElement?.tagName })`,
  );
  check(
    "clicking the screen captures the keyboard",
    captured.value?.ring === "true" && /Ctrl\+Alt\+Esc/.test(captured.value?.hint ?? ""),
    JSON.stringify(captured.value),
  );
  await b.screenshot(shot("07-session-captured-dark-zh"));
  await press(L().quality);
  await delay(300);
  await b.screenshot(shot("08-session-quality-dark-zh"));
  await press(L().cad);
  await press(L().viewOnly);
  await delay(300);
  const viewOnly = await b.peek(
    `({ inert: document.querySelector("canvas").hasAttribute("inert"), hint: document.querySelector("[data-testid=keyboard-hint]")?.textContent })`,
  );
  check("view only blocks the canvas", viewOnly.value?.inert === true, viewOnly.value?.hint);
  await b.screenshot(shot("09-session-view-only-dark-zh"));
  await disconnect();

  // 5. A device whose key changed: tamper with the stored key, then connect.
  await open({ language: "en", theme: "light" });
  await b.peek(`(async () => {
    const db = await new Promise((resolve, reject) => { const r = indexedDB.open("kubedesk-web-keys"); r.onsuccess = () => resolve(r.result); r.onerror = () => reject(r.error); });
    const key = "peer:" + location.origin + ":${TEST_DEVICE_ID}";
    await new Promise((resolve, reject) => { const tx = db.transaction("keys", "readwrite"); tx.objectStore("keys").put(crypto.getRandomValues(new Uint8Array(32)), key); tx.oncomplete = resolve; tx.onerror = () => reject(tx.error); });
    db.close();
    return true;
  })()`);
  await submit(TEST_DEVICE_ID, TEST_DEVICE_PASSWORD);
  await b.waitFor("[role=dialog]", 20_000);
  await delay(300);
  await b.screenshot(shot("10-key-changed-light-en"));
  const warning = await b.text("[role=dialog]");
  check(
    "a changed key gets its own warning",
    /key has changed/.test(warning ?? "") && /another channel/.test(warning ?? ""),
  );
  await b.click("[role=dialog] button:first-child");
  await b.waitFor("[role=alert]", 20_000);
  await b.screenshot(shot("11-key-rejected-light-en"));

  // 5b. The account API the device picker uses, against the real server. The picker's own form
  // cannot be driven here: as soon as a sign-in form appears, the test browser's extensions attach
  // a frame that blocks every bsk command on the page. Component tests cover the picker.
  const api = `${stack.origin}/api/v1`;
  const login = await (
    await fetch(`${api}/auth/login`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(TEST_ACCOUNT),
    })
  ).json();
  const devices = await (
    await fetch(`${api}/devices?limit=200`, {
      headers: { Authorization: `Bearer ${login.access_token}` },
    })
  ).json();
  const listed = devices.items?.find((item) => item.id === TEST_DEVICE_ID);
  check(
    "the account API lists the synthetic device as online, in the shape the picker reads",
    listed?.online === true && typeof listed?.name === "string" && Array.isArray(listed?.tags),
    JSON.stringify(listed)?.slice(0, 80),
  );

  // 6. Phone and tablet layouts.
  await emulated("iphone-14");
  await open({ language: "en", theme: "dark", fresh: false });
  await b.screenshot(shot("12-connect-phone-dark-en"));
  const overflow = await b.peek(
    `document.documentElement.scrollWidth > document.documentElement.clientWidth`,
  );
  check("the phone layout has no horizontal scroll", overflow.value === false);
  await emulated("ipad-mini");
  await open({ language: "en", theme: "light", fresh: false });
  // The device key was replaced above, so trust it again through the dialog.
  await b.peek(`(async () => {
    const db = await new Promise((resolve, reject) => { const r = indexedDB.open("kubedesk-web-keys"); r.onsuccess = () => resolve(r.result); r.onerror = () => reject(r.error); });
    await new Promise((resolve, reject) => { const tx = db.transaction("keys", "readwrite"); tx.objectStore("keys").delete("peer:" + location.origin + ":${TEST_DEVICE_ID}"); tx.oncomplete = resolve; tx.onerror = () => reject(tx.error); });
    db.close();
    return true;
  })()`);
  await submit(TEST_DEVICE_ID, TEST_DEVICE_PASSWORD);
  await b.waitFor("[role=dialog]", 20_000);
  await b.click("[role=dialog] button:last-child");
  await waitForVideo();
  await toolbar();
  await b.screenshot(shot("13-session-tablet-light-en"));
  const touchTools = await b.peek(
    `[...document.querySelectorAll("[role=toolbar] button")].map((x) => x.getAttribute("aria-label")).filter(Boolean)`,
  );
  check(
    "touch devices get the on-screen keyboard and scroll buttons",
    touchTools.value?.includes("Show on-screen keyboard") &&
      touchTools.value?.includes("Scroll mode"),
    JSON.stringify(touchTools.value),
  );
  await disconnect();
  await b.restart(); // a new window drops the device emulation

  // 7. Plain http outside localhost: the page says it needs https.
  const lan = lanAddress();
  if (lan) {
    const origin = await stack.serveStatic(lan);
    await open({ language: "en", theme: "light", base: `${origin}/web/` });
    await delay(500);
    await b.screenshot(shot("14-insecure-http-light-en"));
    const insecure = await b.peek(
      `({ secure: window.isSecureContext, disabled: document.querySelector("button[type=submit]").disabled, notice: document.querySelector("[role=alert]")?.textContent })`,
    );
    check(
      "plain http outside localhost shows the https notice and cannot connect",
      insecure.value?.secure === false &&
        insecure.value?.disabled === true &&
        /needs https/.test(insecure.value?.notice ?? ""),
      insecure.value?.notice?.slice(0, 40),
    );
  } else {
    console.log("skip  insecure-context check (no LAN address)");
  }

  // 8. Hosting by the server itself: static files, deep links and the page policy.
  const hosted = await fetch(`${stack.origin}/web/`);
  const deep = await fetch(`${stack.origin}/web/session`);
  check(
    "the server hosts the build at /web/ and answers deep links with the page",
    hosted.ok && deep.ok && (await deep.text()).includes('id="root"'),
  );
  const policy = hosted.headers.get("content-security-policy") ?? "";
  if (/'wasm-unsafe-eval'|'unsafe-eval'/.test(policy)) {
    check("the server's page policy allows WebAssembly", true);
  } else {
    warn(
      "the server's page policy blocks WebAssembly",
      "script-src lacks 'wasm-unsafe-eval', so a build hosted at /web/ cannot start the encryption core",
    );
  }
  console.log(JSON.stringify({ report, account: TEST_ACCOUNT.username }));
} catch (error) {
  process.exitCode = 1;
  console.error(error);
  for (const command of ["sync", "console", "network"]) {
    try {
      writeFileSync(
        join(report, `${command}-failure.json`),
        JSON.stringify(await b.run(command), null, 2),
      );
    } catch {
      /* keep the original failure */
    }
  }
} finally {
  writeFileSync(join(report, "results.json"), JSON.stringify(results, null, 2));
  try {
    await b.emulate("off");
  } catch {
    /* nothing to restore */
  }
  try {
    // A page with a live session asks to confirm before it is closed, which would block the
    // window from closing; end the session through the page first.
    await b.peek(`(async () => {
      const wait = (ms) => new Promise((done) => setTimeout(done, ms));
      const bar = () => document.querySelector("[role=toolbar]");
      if (!bar()) {
        document.querySelector("button[aria-label='Show controls'], button[aria-label='显示控制栏']")?.click();
        await wait(300);
      }
      const names = ["Disconnect", "断开连接"];
      const button = [...(bar()?.querySelectorAll("button") ?? [])].find((x) => names.includes(x.getAttribute("aria-label") ?? ""));
      button?.click();
      await wait(500);
      return Boolean(button);
    })()`);
  } catch {
    /* the page may not be readable; stopping the window is attempted anyway */
  }
  try {
    await b.stop();
  } catch (error) {
    console.error(error);
  }
  await stack.stop();
}
