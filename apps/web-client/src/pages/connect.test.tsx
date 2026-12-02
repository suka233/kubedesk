import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, describe, expect, test, vi } from "vitest";
import { rememberDevice } from "../lib/recent";
import { fakeCreateClient } from "../test/fakes";
import { renderApp } from "../test/render";
import { normalizeDeviceId } from "./connect";

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("connect form", () => {
  test("normalizeDeviceId drops whitespace pasted from chat messages", () => {
    expect(normalizeDeviceId(" a123 4567\n")).toBe("a1234567");
  });

  test("the button waits for a device ID", async () => {
    renderApp("/");
    const button = await screen.findByRole("button", { name: "Connect" });
    expect(button).toBeDisabled();
    await userEvent.setup().type(screen.getByLabelText("Device ID"), "a1234");
    expect(button).toBeEnabled();
  });

  test("prefills an ordinary device link using the existing peer parameter", async () => {
    renderApp("/?peer=device-one&id=ignored");
    expect(await screen.findByLabelText("Device ID")).toHaveValue("device-one");
  });

  test("resolves the guest parameter and sends it through rendezvous", async () => {
    const code = "1".repeat(43);
    const fetch = vi
      .fn<typeof globalThis.fetch>()
      .mockResolvedValue(Response.json({ device_id: "device-one" }));
    const fake = fakeCreateClient();
    const { history } = renderApp(`/?guest=${code}`, { fetch, createClient: fake.create });
    const field = await screen.findByLabelText("Device ID");
    await waitFor(() => expect(field).toHaveValue("device-one"));
    expect(field).toHaveAttribute("readonly");
    expect(fetch).toHaveBeenCalledWith(
      expect.stringContaining(`/api/v1/integrations/sessions/${code}`),
      expect.objectContaining({ method: "GET", headers: { Accept: "application/json" } }),
    );
    await userEvent.setup().click(screen.getByRole("button", { name: "Connect" }));
    await waitFor(() => expect(history.location.pathname).toBe("/session"));
    expect(history.location.search).toBe("");
    expect(fake.connects[0]).toMatchObject({
      peerId: "device-one",
      password: "",
      connectCode: code,
    });
  });

  test("an expired guest link cannot fall back to a password connection", async () => {
    const fetch = vi
      .fn<typeof globalThis.fetch>()
      .mockResolvedValue(
        Response.json({ code: "not_found", message: "Not found" }, { status: 404 }),
      );
    renderApp("/?guest=expired-code&peer=device-one", { fetch });
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Ask the sender to create a new one",
    );
    expect(screen.getByLabelText("Device ID")).toHaveValue("");
    expect(screen.getByRole("button", { name: "Connect" })).toBeDisabled();
  });

  test("duplicate guest parameters do not trigger a lookup", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>();
    renderApp("/?guest=first&guest=second", { fetch });
    expect(await screen.findByRole("alert")).toHaveTextContent("This link is no longer valid");
    expect(fetch).not.toHaveBeenCalled();
  });

  test("explains an ID that cannot exist instead of connecting", async () => {
    const fake = fakeCreateClient();
    const { history } = renderApp("/", { createClient: fake.create });
    const user = userEvent.setup();
    await user.type(await screen.findByLabelText("Device ID"), "1bad id!");
    await user.click(screen.getByRole("button", { name: "Connect" }));

    expect(await screen.findByText(/start with a letter/)).toBeInTheDocument();
    expect(fake.connects).toHaveLength(0);
    expect(history.location.pathname).toBe("/");
  });

  test("connects with the normalized ID and moves to the session page", async () => {
    const fake = fakeCreateClient({
      script: async (options) => {
        await options.onSas?.({
          peerId: "a1234567",
          name: "Office PC",
          fingerprint: "ABCD-EFGH",
          sas: "246810",
          firstUse: true,
        });
      },
    });
    const { history } = renderApp("/", { createClient: fake.create });
    const user = userEvent.setup();
    await user.type(await screen.findByLabelText("Device ID"), "a123 4567");
    await user.type(screen.getByLabelText("Password"), "hunter2");
    await user.click(screen.getByRole("button", { name: "Connect" }));

    await waitFor(() => expect(history.location.pathname).toBe("/session"));
    expect(await screen.findByRole("dialog", { name: /Verify the device/ })).toBeInTheDocument();
    expect(fake.connects[0]).toMatchObject({ peerId: "a1234567", password: "hunter2" });
  });

  test("the password is not kept after submitting", async () => {
    const fake = fakeCreateClient({ failWith: new Error("authentication failed") });
    renderApp("/", { createClient: fake.create });
    const user = userEvent.setup();
    await user.type(await screen.findByLabelText("Device ID"), "a1234567");
    await user.type(screen.getByLabelText("Password"), "hunter2");
    await user.click(screen.getByRole("button", { name: "Connect" }));
    await screen.findByRole("heading", { name: "Wrong password" });
    await user.click(screen.getByRole("button", { name: "Try again" }));

    // Back on the form with the device filled in and the password empty.
    expect(await screen.findByLabelText("Device ID")).toHaveValue("a1234567");
    expect(screen.getByLabelText("Password")).toHaveValue("");
    expect(screen.getByLabelText("Password")).toHaveFocus();
  });

  test("recent devices fill the form and can be forgotten", async () => {
    rememberDevice({ id: "a1234567", name: "Office PC" }, localStorage);
    renderApp("/");
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: /Office PC/ }));
    expect(screen.getByLabelText("Device ID")).toHaveValue("a1234567");

    await user.click(screen.getByRole("button", { name: "Forget a1234567" }));
    expect(screen.queryByRole("button", { name: /Office PC/ })).not.toBeInTheDocument();
  });

  test("shows Chinese when asked", async () => {
    renderApp("/", { locale: "zh" });
    expect(await screen.findByRole("heading", { name: "连接远程设备" })).toBeInTheDocument();
  });
});

describe("unsupported contexts", () => {
  test("plain http outside localhost says the page needs https and cannot connect", async () => {
    renderApp("/", { browser: { secureContext: false } });
    const alert = await screen.findByRole("alert");
    expect(alert).toHaveTextContent("This page needs https");
    expect(alert).toHaveTextContent("localhost");
    expect(screen.getByRole("button", { name: "Connect" })).toBeDisabled();
  });

  test("a browser without WebCodecs says so", async () => {
    renderApp("/", { browser: { webCodecs: false } });
    expect(await screen.findByRole("alert")).toHaveTextContent("can't decode video");
    expect(screen.getByRole("button", { name: "Connect" })).toBeDisabled();
  });

  test("blocked browser storage says so", async () => {
    renderApp("/", { browser: { indexedDb: false } });
    expect(await screen.findByRole("alert")).toHaveTextContent("Browser storage is blocked");
  });
});
