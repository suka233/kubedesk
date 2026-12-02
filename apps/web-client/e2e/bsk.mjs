// A thin driver around the `bsk` command line for the browser checks. It always works in the
// background Agent Window, re-synchronises before every write, and never replays a write whose
// effect is unknown.
import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const exec = promisify(execFile);
const delay = (ms) => new Promise((done) => setTimeout(done, ms));

function field(value, name) {
  if (!value || typeof value !== "object") return undefined;
  if (Object.hasOwn(value, name)) return value[name];
  for (const item of Object.values(value)) {
    const found = field(item, name);
    if (found !== undefined) return found;
  }
  return undefined;
}

export class ExtensionFrameError extends Error {
  constructor() {
    super("A browser extension injected a frame that the debugger may not access");
  }
}

export class Bsk {
  constructor({ bin = process.env.BSK_BIN ?? join(homedir(), ".local/bin/bsk"), scope }) {
    this.bin = bin;
    this.scope = scope;
    this.session = undefined;
    this.context = undefined;
  }

  async raw(args) {
    const { stdout } = await exec(this.bin, ["--scope", this.scope, ...args], {
      maxBuffer: 8 * 1024 * 1024,
    });
    return stdout;
  }

  async doctor() {
    const text = await this.raw(["doctor"]);
    if (/FAIL/.test(text) || !/extension connected/.test(text)) {
      throw new Error("bsk doctor did not confirm a connected browser extension");
    }
    return text;
  }

  async start(incognito = process.env.BSK_INCOGNITO === "1") {
    const out = await this.raw([
      "session",
      "start",
      "--no-focus",
      "--json",
      ...(incognito ? ["--incognito"] : []),
    ]);
    this.session = JSON.parse(out).session_id;
    if (!this.session) throw new Error("bsk did not return a session ID");
  }

  async stop() {
    if (!this.session) return;
    await this.raw(["session", "stop", this.session, "--json"]);
    this.session = undefined;
  }

  async sync() {
    const current = JSON.parse(
      await this.raw(["cooperate", "sync", "--session", this.session, "--json"]),
    );
    this.context = field(current, "context_id") ?? this.context;
    return current;
  }

  /**
   * Runs `action` again when bsk refused it before sending anything: the page changed after the
   * observation it was based on (`effect_state: none`), or the browser's input clock moved and the
   * native event was withheld (`press_sent: false`). Retrying is safe in both cases; any other
   * failure, or an unknown effect, is thrown untouched.
   */
  async untilStill(action, attempts = 4) {
    for (let attempt = 1; ; attempt++) {
      try {
        return await action();
      } catch (error) {
        const text = String(error.stdout ?? "");
        // The second form (a stale input clock) also says the event "was not sent".
        const refused =
          (/observation_changed/.test(text) && /"effect_state": "none"/.test(text)) ||
          (/input_clock_unavailable/.test(text) && /"press_sent": false/.test(text));
        if (!refused || attempt >= attempts) throw error;
        await delay(300);
      }
    }
  }

  /** Runs one bsk command; write commands first re-synchronise and carry the context. */
  run(command, args = [], options = {}) {
    return options.write
      ? this.untilStill(() => this.runOnce(command, args, options))
      : this.runOnce(command, args, options);
  }

  async runOnce(command, args = [], { write = false, carry = write } = {}) {
    let observation;
    if (write) {
      observation = (await this.sync()).observation_id;
      if (!this.context) throw new Error("Browser control is not available for the next action");
    }
    const flags = ["--session", this.session];
    if (carry && this.context) flags.push("--context", this.context);
    if (observation && (command === "evaluate" || command === "emulate"))
      flags.push("--observation", observation);
    const text = await this.raw([command, ...args, ...flags, "--json"]);
    const result = JSON.parse(text);
    if (result.ok === false || result.error) throw new Error(JSON.stringify(result));
    this.context = field(result, "context_id") ?? this.context;
    return result;
  }

  /** Navigation needs a fresh observation once the tab has been read. */
  navigate(url) {
    return this.untilStill(async () => {
      let observation;
      try {
        observation = (await this.sync()).observation_id;
      } catch {
        // A fresh tab (about:blank) cannot be observed yet; the first navigation needs none.
      }
      return this.runOnce(
        "navigate",
        [url, ...(observation ? ["--observation", observation] : [])],
        {
          carry: true,
        },
      );
    });
  }

  click(selector) {
    return this.run("click", [selector], { write: true });
  }

  fill(selector, value) {
    return this.run("fill", [selector, "--value", value], { write: true });
  }

  /** Runs a script in the page; `expect` names facts about the page the script relies on. */
  evaluate(script, expect) {
    const extra = expect ? ["--expect", JSON.stringify(expect)] : [];
    return this.run("evaluate", [script, ...extra], { write: true });
  }

  /**
   * Reads page state with a script (or makes a harmless local change such as a saved preference).
   * Pages that keep changing, whether from live statistics or from a browser extension adding
   * elements, invalidate a strict observation between the sync and the script, so this runs
   * unverified; its result says `verified: false`. Do not use it for anything with side effects
   * on the page's own state.
   */
  async peek(script) {
    await this.sync();
    return this.run("evaluate", [script, "--unverified"], { carry: true });
  }

  /**
   * Types into a field through the page itself, for values bsk does not expose (passwords).
   * Only used for local test credentials on the loopback stack.
   */
  setValue(selector, value) {
    return this.evaluate(`(() => {
      const el = document.querySelector(${JSON.stringify(selector)});
      if (!(el instanceof HTMLInputElement)) throw new Error("No such input");
      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
      setter.call(el, ${JSON.stringify(value)});
      el.dispatchEvent(new Event("input", { bubbles: true }));
      return el.value.length;
    })()`);
  }

  async text(selector) {
    const result = await this.run("read", [
      "--selector",
      selector,
      "--fields-json",
      JSON.stringify([{ key: "text", read: "text" }]),
    ]);
    return field(result, "text");
  }

  async exists(selector) {
    const result = await this.run("read", [
      "--selector",
      selector,
      "--fields-json",
      JSON.stringify([{ key: "present", read: "exists" }]),
    ]);
    return field(result, "present") === true;
  }

  /**
   * Waits for `selector`. A browser extension (page translators, for instance) can inject a frame
   * that Chrome forbids the debugger to touch; that is reported as `ExtensionFrameError` so a
   * caller can start over in a fresh window instead of retrying on a page it cannot read.
   */
  async waitFor(selector, timeout = 30_000) {
    const deadline = Date.now() + timeout;
    while (Date.now() < deadline) {
      try {
        if (await this.exists(selector)) return;
      } catch (error) {
        if (/cdp_extension_access_denied/.test(String(error.stdout ?? error.message))) {
          throw new ExtensionFrameError();
        }
        throw error;
      }
      await delay(250);
    }
    throw new Error(`Page condition was not satisfied: ${selector}`);
  }

  /** Closes the window and opens a fresh one. */
  async restart() {
    try {
      await this.stop();
    } catch {
      this.session = undefined;
    }
    this.context = undefined;
    await this.start();
  }

  /** Emulates a device preset (viewport, touch, user agent), or clears emulation with "off". */
  async emulate(device) {
    if (device === "off") {
      try {
        await this.sync();
      } catch {
        // Unreadable page: try with the last known context.
      }
      const context = this.context ? ["--context", this.context] : [];
      await this.raw(["emulate", "--off", "--session", this.session, ...context]);
    } else {
      await this.run("emulate", ["--device", device], { write: true });
    }
  }

  async screenshot(file) {
    await this.run("screenshot", ["--out", file]);
  }
}
