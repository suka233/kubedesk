import { KubeDeskWeb, type QualityOptions, type WebSession } from "@kubedesk/web-sdk";
import "./style.css";

function element<T extends HTMLElement>(id: string): T {
  const found = document.getElementById(id);
  if (!found) throw new Error(`Missing page element ${id}`);
  return found as T;
}

const server = element<HTMLInputElement>("server");
const peer = element<HTMLInputElement>("peer");
const password = element<HTMLInputElement>("password");
const connect = element<HTMLButtonElement>("connect");
const disconnect = element<HTMLButtonElement>("disconnect");
const display = element<HTMLSelectElement>("display");
const quality = element<HTMLSelectElement>("quality");
const status = element("status");
const trust = element("trust");
const statistics = element("stats");
const canvas = element<HTMLCanvasElement>("display-canvas");
let client: KubeDeskWeb | undefined;
let session: WebSession | undefined;
let cancelTrust: (() => void) | undefined;
server.value = location.origin;

function state(message: string, value: string): void {
  status.textContent = message;
  status.dataset.state = value;
}
function verify(message: string, details: string): Promise<boolean> {
  element("trust-message").textContent = message;
  element("trust-details").textContent = details;
  trust.hidden = false;
  const accept = element<HTMLButtonElement>("verify");
  const decline = element<HTMLButtonElement>("cancel");
  accept.focus();
  return new Promise((resolve) => {
    const abort = new AbortController();
    const finish = (approved: boolean) => {
      abort.abort();
      trust.hidden = true;
      cancelTrust = undefined;
      resolve(approved);
    };
    cancelTrust = () => finish(false);
    accept.addEventListener("click", () => finish(true), { signal: abort.signal });
    decline.addEventListener("click", () => finish(false), { signal: abort.signal });
  });
}

element<HTMLFormElement>("connection").addEventListener("submit", async (event) => {
  event.preventDefault();
  connect.disabled = true;
  disconnect.disabled = false;
  state("Connecting to the server…", "connecting");
  const secret = password.value;
  password.value = "";
  try {
    client = await KubeDeskWeb.create({
      server: server.value,
      onServerTrust: ({ key }) =>
        verify(
          "Verify this server key through a trusted channel before continuing over HTTP.",
          btoa(String.fromCharCode(...key)),
        ),
    });
    session = await client.connect({
      peerId: peer.value,
      password: secret,
      onSas: ({ peerId, sas, fingerprint }) =>
        verify(
          "Compare this code with the controlled device. Continue only when it matches.",
          `Device: ${peerId}\nSAS: ${sas}\nKey: ${fingerprint}`,
        ),
      onPeerKeyChanged: ({ fingerprint }) =>
        verify(
          "This device's public key changed. Verify the replacement through a trusted channel.",
          `New fingerprint: ${fingerprint}`,
        ),
    });
    session.attach(canvas);
    quality.disabled = false;
    session.on("state", (value) =>
      state(value === "ready" ? "Connected · encrypted relay" : value, value),
    );
    session.on("displays", (displays) => {
      display.replaceChildren(
        ...displays.map(
          (item) => new Option(`${item.name} · ${item.width} × ${item.height}`, item.id),
        ),
      );
      display.disabled = displays.length === 0;
    });
    session.on("stats", (stats) => {
      statistics.dataset.json = JSON.stringify(stats);
      statistics.dataset.ready = String(
        stats.receivedFrames > 30 && stats.decodedFrames > 30 && stats.decodeFps > 0,
      );
      statistics.textContent = `Received ${stats.receivedFrames} · Decoded ${stats.decodedFrames} · ${stats.decodeFps.toFixed(1)} fps · RTT ${stats.rttMs.toFixed(0)} ms`;
      element("placeholder").hidden = stats.decodedFrames > 0;
    });
    session.on("closed", (info) => {
      state(
        `${info.authenticated ? "Closed" : "Disconnected"}: ${info.reason}`,
        info.authenticated ? "closed" : "error",
      );
      connect.disabled = false;
      disconnect.disabled = true;
      display.disabled = true;
      quality.disabled = true;
      void client?.close();
    });
  } catch (error) {
    state(error instanceof Error ? error.message : String(error), "error");
    connect.disabled = false;
    disconnect.disabled = true;
    await client?.close();
    client = undefined;
  }
});

disconnect.addEventListener("click", async () => {
  cancelTrust?.();
  await client?.close();
});
display.addEventListener("change", () => {
  try {
    session?.selectDisplay(display.value);
  } catch (error) {
    state(String(error), "error");
  }
});
quality.addEventListener("change", () => {
  try {
    session?.setQuality({
      preset: quality.value as NonNullable<QualityOptions["preset"]>,
      automatic: true,
    });
  } catch (error) {
    state(String(error), "error");
  }
});
