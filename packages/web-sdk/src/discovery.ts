import { equalBytes } from "./storage";
import type { CreateOptions, KeyStorage } from "./types";

export function serverOrigin(server: string, pageProtocol = globalThis.location?.protocol): string {
  const url = new URL(server.includes("://") ? server : `https://${server}`);
  if (
    !["http:", "https:"].includes(url.protocol) ||
    url.username ||
    url.password ||
    url.pathname !== "/" ||
    url.search ||
    url.hash
  )
    throw new Error("Server must be an HTTP(S) origin without credentials or a path");
  if (pageProtocol === "https:" && url.protocol !== "https:") {
    throw new Error("An HTTPS page requires an HTTPS server and WSS sockets");
  }
  return url.origin;
}

export function websocketUrl(address: string, secure: boolean): string {
  const url = new URL(address);
  if (!["ws:", "wss:"].includes(url.protocol) || url.username || url.password || url.hash) {
    throw new Error("Invalid WebSocket endpoint");
  }
  if (secure && url.protocol !== "wss:") throw new Error("Secure connections require WSS");
  return url.href;
}

export async function discover(
  origin: string,
  storage: KeyStorage,
  options: CreateOptions,
): Promise<{ ws: string; key: Uint8Array }> {
  const response = await fetch(`${origin}/.well-known/kubedesk`, {
    credentials: "omit",
    redirect: "error",
    signal: AbortSignal.timeout(10_000),
  });
  if (!response.ok) throw new Error(`Discovery failed (${response.status})`);
  const reader = response.body?.getReader();
  if (!reader) throw new Error("Empty discovery response");
  const chunks: Uint8Array[] = [];
  let length = 0;
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      length += value.length;
      if (length > 65_536) throw new Error("Discovery response is too large");
      chunks.push(value);
    }
  } finally {
    await reader.cancel();
    reader.releaseLock();
  }
  const bytes = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.length;
  }
  const info = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes)) as Record<
    string,
    unknown
  >;
  if (info.version !== 1 || typeof info.ws !== "string" || typeof info.server_key !== "string") {
    throw new Error("Unsupported discovery document");
  }
  const key = Uint8Array.from(atob(info.server_key), (character) => character.charCodeAt(0));
  if (key.length !== 32) throw new Error("Invalid server public key");
  const name = `server:${origin}`;
  const cached = await storage.get(name);
  if (options.serverKey && !equalBytes(key, options.serverKey))
    throw new Error("Server key differs from the explicit pin");
  if (cached && !equalBytes(key, cached))
    throw new Error("Server key changed; verify and replace the saved pin out of band");
  if (!cached && !options.serverKey && new URL(origin).protocol === "http:") {
    const loopback = ["127.0.0.1", "localhost", "[::1]"].includes(new URL(origin).hostname);
    if (
      !loopback &&
      !(await options.onServerTrust?.({ server: origin, key: new Uint8Array(key) }))
    ) {
      throw new Error("First use over HTTP requires explicit server-key verification");
    }
  }
  if (
    !(await storage.compareAndSet(name, cached, key)) &&
    !equalBytes(await storage.get(name), key)
  ) {
    throw new Error("Server pin changed in another tab");
  }
  return { ws: websocketUrl(info.ws, origin.startsWith("https:")), key };
}
