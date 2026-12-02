// Starts the loopback services the browser checks need: a throw-away server, a synthetic
// headless device and, optionally, the Vite dev server. Nothing here talks to a remote host.
import { spawn } from "node:child_process";
import { once } from "node:events";
import {
  createWriteStream,
  existsSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readFileSync,
  rmSync,
  symlinkSync,
} from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const repoRoot = fileURLToPath(new URL("../../../", import.meta.url));
export const appRoot = fileURLToPath(new URL("../", import.meta.url));

export const delay = (ms) => new Promise((done) => setTimeout(done, ms));

/** Local test credentials; they only ever exist on the throw-away server started below. */
export const TEST_DEVICE_ID = "device-web";
export const TEST_DEVICE_PASSWORD = "browser test password";
export const TEST_ACCOUNT = { username: "admin", password: "browser test account password" };

async function freePort() {
  const listener = createServer();
  listener.listen(0, "127.0.0.1");
  await once(listener, "listening");
  const address = listener.address();
  if (!address || typeof address === "string") throw new Error("No local TCP port");
  await new Promise((closed) => listener.close(closed));
  return address.port;
}

async function ready(url, child) {
  const deadline = Date.now() + 30_000;
  while (Date.now() < deadline) {
    if (child.exitCode !== null) throw new Error(`Local process exited: ${url}`);
    try {
      if ((await fetch(url)).ok) return;
    } catch {
      /* still starting */
    }
    await delay(200);
  }
  throw new Error(`Local listener did not start: ${url}`);
}

/**
 * @param {object} options
 * @param {string} options.logDir directory for the process logs
 * @param {boolean} [options.vite] also serve the built page with `vite preview`, proxied to the server
 * @param {string[]} [options.hostArgs] extra arguments for the synthetic device
 */
export async function startStack({ logDir, vite = false, hostArgs = [] }) {
  mkdirSync(logDir, { recursive: true });
  const data = mkdtempSync(join(tmpdir(), "web-client-"));
  const children = [];
  const streams = [];
  const binaries = resolve(process.env.KD_BIN_DIR ?? join(repoRoot, "target/debug"));
  for (const name of ["kubedesk-server", "kubedesk"]) {
    if (!existsSync(join(binaries, name))) {
      throw new Error(
        `Missing ${join(binaries, name)}. Run "cargo build -p kd-server -p kd-cli" or set KD_BIN_DIR.`,
      );
    }
  }

  const start = (command, args, log, options = {}) => {
    const file = join(logDir, log);
    const output = createWriteStream(file, { fd: openSync(file, "w") });
    const child = spawn(command, args, {
      cwd: repoRoot,
      stdio: ["ignore", "pipe", "pipe"],
      detached: process.platform !== "win32",
      ...options,
    });
    child.stdout.pipe(output, { end: false });
    child.stderr.pipe(output, { end: false });
    children.push(child);
    streams.push(output);
    return child;
  };

  const stop = async () => {
    for (const child of children.reverse()) {
      if (child.exitCode !== null || child.signalCode !== null) continue;
      const signal = (name) => {
        try {
          process.kill(-child.pid, name);
        } catch (error) {
          if (error.code !== "ESRCH") throw error;
        }
      };
      signal("SIGTERM");
      await Promise.race([once(child, "exit"), delay(5000)]);
      if (child.exitCode === null && child.signalCode === null) {
        signal("SIGKILL");
        await once(child, "exit");
      }
    }
    for (const stream of streams) stream.end();
    rmSync(data, { recursive: true, force: true });
  };

  try {
    const web = join(data, "web");
    mkdirSync(web);
    symlinkSync(join(appRoot, "dist"), join(web, "web"));
    const serverPort = await freePort();
    const origin = `http://127.0.0.1:${serverPort}`;
    const server = start(
      join(binaries, "kubedesk-server"),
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
        web,
      ],
      "server.log",
      {
        env: {
          ...process.env,
          KD_BOOTSTRAP_ADMIN: `${TEST_ACCOUNT.username}:${TEST_ACCOUNT.password}`,
        },
      },
    );
    await ready(`${origin}/healthz`, server);

    const startHost = async (id, extra = hostArgs, log = `host-${id}.log`) => {
      const host = start(
        join(binaries, "kubedesk"),
        [
          "--data-dir",
          join(data, `host-${id}`),
          "serve",
          "--server",
          origin,
          "--listen",
          "127.0.0.1:0",
          "--id",
          id,
          "--password",
          TEST_DEVICE_PASSWORD,
          "--pattern",
          "--approve",
          "auto",
          ...extra,
        ],
        log,
      );
      const deadline = Date.now() + 30_000;
      while (!readFileSync(join(logDir, log), "utf8").includes(`Hosting ID=${id}`)) {
        if (host.exitCode !== null || Date.now() > deadline) {
          throw new Error(`Device ${id} did not register`);
        }
        await delay(200);
      }
      return host;
    };
    await startHost(TEST_DEVICE_ID);

    let viteOrigin;
    if (vite) {
      const vitePort = await freePort();
      viteOrigin = `http://127.0.0.1:${vitePort}`;
      const viteChild = start(
        "pnpm",
        [
          "--filter",
          "@kubedesk/web-client",
          "preview",
          "--host",
          "127.0.0.1",
          "--port",
          String(vitePort),
          "--strictPort",
        ],
        "vite.log",
        { env: { ...process.env, KD_SERVER_ORIGIN: origin } },
      );
      await ready(`${viteOrigin}/web/`, viteChild);
    }
    /** Serves the built page on another address without any proxy, for the insecure-context check. */
    const serveStatic = async (host) => {
      const port = await freePort();
      const child = start(
        "pnpm",
        [
          "--filter",
          "@kubedesk/web-client",
          "preview",
          "--host",
          host,
          "--port",
          String(port),
          "--strictPort",
        ],
        "static.log",
        { env: { ...process.env, KD_SERVER_ORIGIN: "http://127.0.0.1:9" } },
      );
      await ready(`http://${host}:${port}/web/`, child);
      return `http://${host}:${port}`;
    };
    return { origin, viteOrigin, data, startHost, serveStatic, stop, binaries, children };
  } catch (error) {
    await stop();
    throw error;
  }
}
