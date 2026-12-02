import { act, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { FakeSession, fakeCreateClient } from "../test/fakes";
import { renderApp } from "../test/render";

const SAS = {
  peerId: "a1234567",
  name: "Office PC",
  fingerprint: "ABCD-EFGH-JKLM-NPQR-STUV",
  sas: "246810",
};

/** Mounts the app and walks it into a live session with the fake client. */
async function goLive(options: { firstUse?: boolean; session?: FakeSession } = {}) {
  const fake = fakeCreateClient({
    ...(options.session ? { session: options.session } : {}),
    script: async (connect) => {
      await connect.onSas?.({ ...SAS, firstUse: options.firstUse ?? false });
    },
  });
  const app = renderApp("/", { createClient: fake.create });
  await screen.findByRole("button", { name: "Connect" });
  await act(async () => {
    await app.services.connection.start({ peerId: "a1234567", password: "" });
  });
  await act(async () => {
    await app.history.push("/session");
  });
  return { ...app, ...fake };
}

function installKeyboardLock() {
  const lock = vi.fn(() => Promise.resolve());
  const unlock = vi.fn();
  Object.defineProperty(navigator, "keyboard", { value: { lock, unlock }, configurable: true });
  return { lock, unlock };
}

afterEach(() => {
  vi.unstubAllGlobals();
  Reflect.deleteProperty(navigator, "keyboard");
});

describe("connecting", () => {
  test("shows each step and lets the person cancel", async () => {
    const fake = fakeCreateClient({ script: () => new Promise(() => {}) });
    const app = renderApp("/", { createClient: fake.create });
    const user = userEvent.setup();
    await screen.findByRole("button", { name: "Connect" });
    await act(async () => {
      void app.services.connection.start({ peerId: "a1234567", password: "" });
      await app.history.push("/session");
    });

    expect(await screen.findByRole("heading", { name: "Connecting to a1234567" })).toBeVisible();
    for (const step of ["Contacting the server", "Reaching the device", "Verifying the device"]) {
      expect(screen.getByText(step)).toBeInTheDocument();
    }

    await user.click(screen.getByRole("button", { name: "Cancel" }));
    expect(await screen.findByRole("heading", { name: "Connect to a device" })).toBeVisible();
    expect(screen.getByLabelText("Device ID")).toHaveValue("a1234567");
  });

  test("a first connection asks for the security code and cannot be dismissed by accident", async () => {
    const fake = fakeCreateClient({
      script: async (connect) => {
        await connect.onSas?.({ ...SAS, firstUse: true });
      },
    });
    const app = renderApp("/", { createClient: fake.create });
    const user = userEvent.setup();
    await screen.findByRole("button", { name: "Connect" });
    await act(async () => {
      void app.services.connection.start({ peerId: "a1234567", password: "" });
      await app.history.push("/session");
    });

    const dialog = await screen.findByRole("dialog", { name: /Verify the device/ });
    expect(dialog).toHaveTextContent("246 810");
    expect(dialog).toHaveTextContent("ABCD-EFGH-JKLM-NPQR-STUV");
    expect(dialog).toHaveTextContent("Office PC (a1234567)");

    await user.keyboard("{Escape}");
    expect(screen.getByRole("dialog", { name: /Verify the device/ })).toBeInTheDocument();

    await user.click(within(dialog).getByRole("button", { name: "The codes match" }));
    expect(await screen.findByRole("toolbar", { name: "Session controls" })).toBeVisible();
  });

  test("a changed device key gets a warning and a separate, explicit choice", async () => {
    const fake = fakeCreateClient({
      script: async (connect) => {
        await connect.onSas?.({ ...SAS, firstUse: false });
        const trusted = await connect.onPeerKeyChanged?.({
          peerId: "a1234567",
          cached: new Uint8Array(32),
          presented: new Uint8Array(32).fill(7),
          fingerprint: "WXYZ-2345-6789-ABCD-EFGH",
        });
        if (!trusted) throw new Error("Peer key changed and was not explicitly approved");
      },
    });
    const app = renderApp("/", { createClient: fake.create });
    const user = userEvent.setup();
    await screen.findByRole("button", { name: "Connect" });
    await act(async () => {
      void app.services.connection.start({ peerId: "a1234567", password: "" });
      await app.history.push("/session");
    });

    const dialog = await screen.findByRole("dialog", { name: /key has changed/ });
    expect(dialog).toHaveTextContent("WXYZ-2345-6789-ABCD-EFGH");
    expect(dialog).toHaveTextContent("another channel");

    await user.click(within(dialog).getByRole("button", { name: "Cancel connection" }));
    expect(await screen.findByRole("heading", { name: "Connection stopped" })).toBeVisible();
  });
});

describe("error page", () => {
  test("explains a wrong password and offers to try again", async () => {
    const fake = fakeCreateClient({ failWith: new Error("authentication failed") });
    const app = renderApp("/", { createClient: fake.create });
    await screen.findByRole("button", { name: "Connect" });
    await act(async () => {
      void app.services.connection.start({ peerId: "a1234567", password: "x" });
      await app.history.push("/session");
    });

    expect(await screen.findByRole("heading", { name: "Wrong password" })).toBeVisible();
    expect(screen.getByRole("alert")).toHaveTextContent("did not accept this password");
    expect(screen.getByText("authentication failed")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Try again" })).toBeVisible();
  });

  test("an unreachable device is explained in Chinese too", async () => {
    const fake = fakeCreateClient({
      failWith: new Error("browser protocol error: peer is offline"),
    });
    const app = renderApp("/", { createClient: fake.create, locale: "zh" });
    await screen.findByRole("button", { name: "连接" });
    await act(async () => {
      void app.services.connection.start({ peerId: "a1234567", password: "" });
      await app.history.push("/session");
    });
    expect(await screen.findByRole("heading", { name: "设备不在线" })).toBeVisible();
    expect(screen.getByText(/a1234567/)).toBeInTheDocument();
  });

  test("a policy that blocks WebAssembly is named, with no retry", async () => {
    const fake = fakeCreateClient({
      failWith: new Error(
        "WebAssembly.instantiateStreaming(): Compiling or instantiating WebAssembly module violates the following Content Security policy directive",
      ),
    });
    const app = renderApp("/", { createClient: fake.create });
    await screen.findByRole("button", { name: "Connect" });
    await act(async () => {
      void app.services.connection.start({ peerId: "a1234567", password: "" });
      await app.history.push("/session");
    });
    expect(
      await screen.findByRole("heading", { name: "The server blocks the encryption module" }),
    ).toBeVisible();
    expect(screen.queryByRole("button", { name: "Try again" })).not.toBeInTheDocument();
  });

  test("a session ended by the device is a calm message, not an alert", async () => {
    const live = await goLive();
    await act(async () => live.session.end({ reason: "Normal", authenticated: true }));
    expect(await screen.findByRole("heading", { name: "Session ended" })).toBeVisible();
    expect(screen.getByRole("status")).toHaveTextContent("a1234567");
  });

  test("opening the session address with no connection goes back to the form", async () => {
    renderApp("/session");
    expect(await screen.findByRole("heading", { name: "Connect to a device" })).toBeVisible();
  });

  test("an unknown address shows the not-found page", async () => {
    renderApp("/nowhere");
    expect(await screen.findByRole("heading", { name: "Page not found" })).toBeVisible();
  });
});

describe("live session", () => {
  beforeEach(() => {
    vi.stubGlobal("requestAnimationFrame", (callback: FrameRequestCallback) =>
      setTimeout(() => callback(0), 0),
    );
  });

  test("attaches the SDK to the canvas and shows the live status", async () => {
    const live = await goLive();
    const canvas = await screen.findByLabelText("Remote screen of Office PC");
    expect(live.session.attached).toBe(canvas);
    expect(screen.getByText("Waiting for the first frame…")).toBeInTheDocument();

    await act(async () =>
      live.session.setStats({
        decodedFrames: 12,
        decodeFps: 29.6,
        rttMs: 12.4,
        bitrateBps: 2_100_000,
      }),
    );
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "Connection details" }));
    const panel = screen.getByText("Encrypted relay").closest("dl") as HTMLElement;
    expect(panel).toHaveTextContent("12 ms");
    expect(panel).toHaveTextContent("30 fps");
    expect(panel).toHaveTextContent("2.1 Mbps");
    expect(screen.getByText("246 810")).toBeInTheDocument();
    expect(screen.getByText("ABCD-EFGH-JKLM-NPQR-STUV")).toBeInTheDocument();
  });

  test("capturing the keyboard follows focus and asks the browser for system shortcuts", async () => {
    const { lock, unlock } = installKeyboardLock();
    await goLive();
    const user = userEvent.setup();
    const canvas = await screen.findByLabelText("Remote screen of Office PC");
    expect(screen.getByTestId("keyboard-hint")).toHaveTextContent("Click the screen to control it");

    await user.click(screen.getByRole("button", { name: "Click the screen to control it" }));
    expect(canvas).toHaveFocus();
    const release = await screen.findByRole("button", { name: "Release keyboard" });
    expect(release).toHaveAttribute("aria-pressed", "true");
    expect(screen.getByTestId("keyboard-hint")).toHaveTextContent("Ctrl+Alt+Esc releases it");
    await waitFor(() => expect(lock).toHaveBeenCalledTimes(1));

    await user.click(release);
    expect(canvas).not.toHaveFocus();
    expect(
      await screen.findByRole("button", { name: "Click the screen to control it" }),
    ).toHaveAttribute("aria-pressed", "false");
    expect(unlock).toHaveBeenCalled();
  });

  test("works without the Keyboard Lock API", async () => {
    await goLive();
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Click the screen to control it" }));
    expect(await screen.findByRole("button", { name: "Release keyboard" })).toBeVisible();
  });

  test("focus moving to the SDK's text field still counts as captured", async () => {
    await goLive();
    await screen.findByLabelText("Remote screen of Office PC");
    // The SDK keeps an invisible text field under <body> and focuses it on every click.
    const editor = document.createElement("textarea");
    document.body.append(editor);
    await act(async () => editor.focus());
    expect(await screen.findByRole("button", { name: "Release keyboard" })).toBeVisible();
    await act(async () => editor.blur());
    expect(
      await screen.findByRole("button", { name: "Click the screen to control it" }),
    ).toBeVisible();
    editor.remove();
  });

  test("Ctrl+Alt+Del presses the three keys together and releases them in reverse", async () => {
    const live = await goLive();
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Send Ctrl+Alt+Del" }));
    expect(live.session.keys).toEqual([
      { code: "ControlLeft", down: true },
      { code: "AltLeft", down: true },
      { code: "Delete", down: true },
      { code: "Delete", down: false },
      { code: "AltLeft", down: false },
      { code: "ControlLeft", down: false },
    ]);
  });

  test("view only stops all input and says so", async () => {
    const live = await goLive();
    const user = userEvent.setup();
    const canvas = await screen.findByLabelText("Remote screen of Office PC");
    await user.click(screen.getByRole("button", { name: "Click the screen to control it" }));
    expect(canvas).toHaveFocus();

    await user.click(screen.getByRole("button", { name: "View only" }));
    expect(canvas).toHaveAttribute("inert");
    expect(canvas).not.toHaveFocus();
    expect(screen.getByTestId("keyboard-hint")).toHaveTextContent("View only");
    expect(screen.getByRole("button", { name: "Send Ctrl+Alt+Del" })).toBeDisabled();
    expect(live.session.keys).toEqual([]);

    await user.click(screen.getByRole("button", { name: "View only" }));
    expect(canvas).not.toHaveAttribute("inert");
  });

  test("a device that only allows viewing locks view only on", async () => {
    const viewing = new FakeSession();
    viewing.permissions = [1];
    await goLive({ session: viewing });
    const canvas = await screen.findByLabelText("Remote screen of Office PC");
    expect(canvas).toHaveAttribute("inert");
    expect(screen.getByTestId("keyboard-hint")).toHaveTextContent("View only");
    const toggle = screen.getByRole("button", { name: "The device only allows viewing" });
    expect(toggle).toBeDisabled();
    expect(toggle).toHaveAttribute("aria-pressed", "true");
  });

  test("picking another display and another quality reaches the session", async () => {
    const live = await goLive();
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Display" }));
    await user.click(screen.getByRole("option", { name: /Display 2/ }));
    expect(live.session.selected).toEqual(["2"]);

    await user.click(screen.getByRole("button", { name: "Quality" }));
    await user.click(screen.getByRole("radio", { name: /High quality/ }));
    await user.click(screen.getByRole("checkbox", { name: /Adapt to the network/ }));
    expect(live.session.quality).toEqual([
      { preset: "high", automatic: true },
      { preset: "high", automatic: false },
    ]);
  });

  test("disconnecting ends the session and returns to the form with the device filled in", async () => {
    const live = await goLive();
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Disconnect" }));
    expect(await screen.findByRole("heading", { name: "Connect to a device" })).toBeVisible();
    expect(live.session.closeCalls).toBe(1);
    expect(screen.getByLabelText("Device ID")).toHaveValue("a1234567");
    expect(live.closedCount()).toBeGreaterThan(0);
  });

  test("closing the tab mid-session asks for confirmation", async () => {
    await goLive();
    await screen.findByRole("toolbar", { name: "Session controls" });
    const event = new Event("beforeunload", { cancelable: true });
    window.dispatchEvent(event);
    expect(event.defaultPrevented).toBe(true);
  });
});
