import { execFile, spawn } from "node:child_process";
import { once } from "node:events";
import {
  createWriteStream,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { createServer } from "node:net";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const exec = promisify(execFile);
const root = fileURLToPath(new URL("../../", import.meta.url));
const report = resolve(
  process.env.KD_E2E_REPORT_DIR ?? mkdtempSync(join(tmpdir(), "web-viewer-report-")),
);
const data = mkdtempSync(join(tmpdir(), "web-viewer-data-"));
const bsk = process.env.BSK_BIN ?? join(homedir(), ".local/bin/bsk");
const browserScope = `web-viewer-${process.pid}`;
const children = [];
const streams = [];
let session;
let context;
mkdirSync(report, { recursive: true });

const delay = (ms) => new Promise((resolveDelay) => setTimeout(resolveDelay, ms));
async function run(command, args, options = {}) {
  const arguments_ = command === bsk ? ["--scope", browserScope, ...args] : args;
  const result = await exec(command, arguments_, {
    cwd: root,
    maxBuffer: 4 * 1024 * 1024,
    ...options,
  });
  return result.stdout;
}
async function checked(command, args) {
  const child = spawn(command, args, { cwd: root, stdio: "inherit" });
  const [code] = await once(child, "exit");
  if (code !== 0) throw new Error(`${command} exited with ${code}`);
}
function start(command, args, log, options = {}) {
  const output = createWriteStream(join(report, log), { fd: openSync(join(report, log), "w") });
  const child = spawn(command, args, {
    cwd: root,
    stdio: ["ignore", "pipe", "pipe"],
    detached: process.platform !== "win32",
    ...options,
  });
  child.stdout.pipe(output, { end: false });
  child.stderr.pipe(output, { end: false });
  children.push(child);
  streams.push(output);
  return child;
}
async function port() {
  const listener = createServer();
  listener.listen(0, "127.0.0.1");
  await once(listener, "listening");
  const address = listener.address();
  if (!address || typeof address === "string") throw new Error("No local TCP port");
  await new Promise((resolveClose) => listener.close(resolveClose));
  return address.port;
}
function field(value, name) {
  if (!value || typeof value !== "object") return undefined;
  if (Object.hasOwn(value, name)) return value[name];
  for (const item of Object.values(value)) {
    const found = field(item, name);
    if (found !== undefined) return found;
  }
}
async function browser(args) {
  console.log(`Browser: ${args[0]} ${args[0] === "evaluate" ? "submit form" : (args[1] ?? "")}`);
  if (session && ["fill", "click", "select", "press", "evaluate"].includes(args[0])) {
    const current = JSON.parse(
      await run(bsk, ["cooperate", "sync", "--session", session, "--json"]),
    );
    context = field(current, "context_id");
    if (!context) throw new Error("Browser control is not available for the next action");
  }
  if (args[0] === "sync") args = ["cooperate", "sync"];
  const flags = session ? ["--session", session] : [];
  if (
    context &&
    session &&
    ["navigate", "fill", "click", "select", "press", "evaluate"].includes(args[0])
  )
    flags.push("--context", context);
  const text = await run(bsk, [...args, ...flags, "--json"]);
  const result = JSON.parse(text);
  if (result.ok === false || result.error) throw new Error(JSON.stringify(result));
  context = field(result, "context_id") ?? context;
  return result;
}
async function waitFor(selector, timeout = 30_000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const result = await browser([
      "read",
      "--selector",
      selector,
      "--fields-json",
      JSON.stringify([{ key: "present", read: "exists" }]),
    ]);
    if (field(result, "present") === true) return result;
    await delay(250);
  }
  throw new Error(`Page condition was not satisfied: ${selector}`);
}
async function ready(url, child) {
  const deadline = Date.now() + 30_000;
  while (Date.now() < deadline) {
    if (child.exitCode !== null) throw new Error(`Local process exited: ${url}`);
    try {
      if ((await fetch(url)).ok) return;
    } catch {
      /* The local listener is still starting. */
    }
    await delay(200);
  }
  throw new Error(`Local listener did not start: ${url}`);
}

try {
  const doctor = await run(bsk, ["doctor"]);
  writeFileSync(join(report, "bsk-doctor.txt"), doctor);
  if (/FAIL/.test(doctor) || !/extension connected/.test(doctor))
    throw new Error("bsk doctor did not confirm a connected browser extension");
  await checked("cargo", ["build", "--locked", "-p", "kd-server", "-p", "kd-cli"]);
  await checked("pnpm", ["--filter", "@kubedesk/web-viewer", "build"]);
  const serverPort = await port(),
    viewerPort = await port();
  const origin = `http://127.0.0.1:${serverPort}`;
  const viewerOrigin = `http://127.0.0.1:${viewerPort}`;
  const binary = resolve(process.env.CARGO_TARGET_DIR ?? join(root, "target"), "debug");
  const server = start(
    join(binary, "kubedesk-server"),
    [
      "--data-dir",
      join(data, "server"),
      "--http-listen",
      `127.0.0.1:${serverPort}`,
      "--quic-listen",
      "127.0.0.1:0",
      "--public-url",
      origin,
      "--web-root",
      "examples/web-viewer/dist",
    ],
    "server.log",
  );
  await ready(`${origin}/healthz`, server);
  const hosted = await fetch(`${origin}/web/`);
  if (!hosted.ok || !(await hosted.text()).includes("Web Viewer"))
    throw new Error("The built viewer was not served at /web/");
  const host = start(
    join(binary, "kubedesk"),
    [
      "--data-dir",
      join(data, "host"),
      "serve",
      "--server",
      origin,
      "--listen",
      "127.0.0.1:0",
      "--id",
      "device-web",
      "--password",
      "browser test password",
      "--pattern",
      "--approve",
      "auto",
    ],
    "host.log",
  );
  const hostDeadline = Date.now() + 30_000;
  while (!readFileSync(join(report, "host.log"), "utf8").includes("Hosting ID=device-web")) {
    if (host.exitCode !== null || Date.now() > hostDeadline)
      throw new Error("Pattern host did not register");
    await delay(200);
  }
  const viewer = start(
    "pnpm",
    ["--filter", "@kubedesk/web-viewer", "dev", "--port", String(viewerPort), "--strictPort"],
    "viewer.log",
    { env: { ...process.env, KD_SERVER_ORIGIN: origin } },
  );
  await ready(`${viewerOrigin}/web/`, viewer);
  const started = JSON.parse(
    await run(bsk, [
      "session",
      "start",
      "--no-focus",
      "--json",
      ...(process.env.BSK_INCOGNITO === "1" ? ["--incognito"] : []),
    ]),
  );
  session = started.session_id;
  if (!session) throw new Error("bsk did not return a session ID");
  await browser(["navigate", `${viewerOrigin}/web/`]);
  const initial = await browser(["sync"]);
  writeFileSync(join(report, "initial.json"), JSON.stringify(initial, null, 2));
  await browser(["fill", "#server", "--value", viewerOrigin]);
  await browser(["fill", "#peer", "--value", "device-web"]);
  const submitted = await browser([
    "evaluate",
    `(() => {
    if (location.origin !== ${JSON.stringify(viewerOrigin)}) throw new Error("Unexpected viewer origin");
    const form = document.getElementById("connection");
    const input = document.getElementById("password");
    const device = document.getElementById("peer");
    if (!(form instanceof HTMLFormElement) || !(input instanceof HTMLInputElement) || !(device instanceof HTMLInputElement) || device.value !== "device-web") throw new Error("Unexpected viewer form");
    input.value = "browser test password";
    input.dispatchEvent(new Event("input", { bubbles: true }));
    form.requestSubmit();
    return { submitted: true };
  })()`,
    "--expect",
    JSON.stringify([{ target: "#peer", field: "value", equals: "device-web" }]),
  ]);
  writeFileSync(join(report, "submitted.json"), JSON.stringify(submitted, null, 2));
  await waitFor("#trust:not([hidden])");
  const trust = await browser(["read", "--selector", "#trust"]);
  writeFileSync(join(report, "trust.json"), JSON.stringify(trust, null, 2));
  await browser(["click", "#verify"]);
  await waitFor('#stats[data-ready="true"]', 45_000);
  await browser(["screenshot", "--out", join(report, "viewer-first.png")]);
  await delay(1200);
  const statsRead = await browser([
    "read",
    "--selector",
    "#stats",
    "--fields-json",
    JSON.stringify([{ key: "statistics", read: "attribute", attribute: "data-json" }]),
  ]);
  writeFileSync(join(report, "statistics-read.json"), JSON.stringify(statsRead, null, 2));
  const stats = JSON.parse(field(statsRead, "statistics") ?? "null");
  if (!stats || stats.receivedFrames <= 30 || stats.decodedFrames <= 30 || stats.decodeFps <= 0)
    throw new Error("Browser video statistics did not pass");
  writeFileSync(
    join(report, "statistics.json"),
    JSON.stringify({ server: origin, viewer: viewerOrigin, ...stats }, null, 2),
  );
  await browser(["screenshot", "--out", join(report, "viewer-second.png")]);
  await browser(["click", "#disconnect"]);
  await waitFor('#status[data-state="closed"]', 10_000);
  writeFileSync(
    join(report, "closed.json"),
    JSON.stringify(await browser(["read", "--selector", "#status"]), null, 2),
  );
  console.log(JSON.stringify({ report, statistics: stats }));
} catch (error) {
  if (session) {
    for (const command of ["sync", "console", "network"]) {
      try {
        writeFileSync(
          join(report, `${command}-failure.json`),
          JSON.stringify(await browser([command]), null, 2),
        );
      } catch {
        /* Preserve the original failure. */
      }
    }
  }
  console.error(error);
  process.exitCode = 1;
} finally {
  if (session) {
    try {
      await run(bsk, ["session", "stop", session, "--json"]);
    } catch (error) {
      console.error(error);
      process.exitCode = 1;
    }
  }
  for (const child of children.reverse()) {
    if (child.exitCode !== null || child.signalCode !== null) continue;
    const terminate = (signal) => {
      try {
        if (process.platform === "win32") child.kill(signal);
        else process.kill(-child.pid, signal);
      } catch (error) {
        if (error.code !== "ESRCH") throw error;
      }
    };
    terminate("SIGTERM");
    await Promise.race([once(child, "exit"), delay(5000)]);
    if (child.exitCode === null && child.signalCode === null) {
      terminate("SIGKILL");
      await once(child, "exit");
    }
  }
  for (const stream of streams) stream.end();
  rmSync(data, { recursive: true, force: true });
}
