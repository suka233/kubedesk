import type { Session } from "@kubedesk/api-client";
import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { db } from "../mocks/db";
import { renderApp } from "../test/render";

const ALEX_DESK = "a52660817";

function liveSession(): Session {
  const session = db.sessions.find((s) => !s.ended_at);
  if (!session) throw new Error("the mock has no live session");
  return session;
}

async function openDrawer(path: string, name: string | RegExp) {
  const rendered = renderApp(path, { signedInAs: "admin" });
  const drawer = await screen.findByRole("dialog", { name });
  return { ...rendered, drawer, user: userEvent.setup() };
}

describe("device drawer", () => {
  test("shows who and what the device is, and opens straight from an address", async () => {
    const { drawer } = await openDrawer(`/devices?id=${ALEX_DESK}`, "Alex's desk");

    const facts = within(drawer);
    expect(await facts.findByText("alex-workstation")).toBeInTheDocument();
    expect(facts.getAllByText(ALEX_DESK).length).toBeGreaterThan(0);
    expect(facts.getByText("Windows")).toBeInTheDocument();
    expect(facts.getByText("11 23H2")).toBeInTheDocument();
    expect(facts.getByText("0.1.4")).toBeInTheDocument();
    expect(facts.getByText("alex.k")).toBeInTheDocument();
    // The group shows both as a fact and as an option of the settings form.
    expect((await facts.findAllByText("Engineering")).length).toBeGreaterThan(0);
    expect(facts.getByRole("heading", { name: "Sessions" })).toBeInTheDocument();
  });

  test("offers remote control in a new tab and says the device still has to agree", async () => {
    const { drawer } = await openDrawer(`/devices?id=${ALEX_DESK}`, "Alex's desk");

    const link = within(drawer).getByRole("link", { name: /Remote control/ });
    expect(link).toHaveAttribute("href", `/web/?peer=${ALEX_DESK}`);
    expect(link).toHaveAttribute("target", "_blank");
    expect(link.getAttribute("rel")).toContain("noopener");
    expect(
      within(drawer).getByText(/device password or the owner's approval is still required/),
    ).toBeInTheDocument();
  });

  test("warns that an offline device cannot be connected to yet", async () => {
    const { drawer } = await openDrawer("/devices?id=a19004502", "build-linux-03");

    expect(within(drawer).getByText(/This device is offline/)).toBeInTheDocument();
    expect(within(drawer).getByRole("link", { name: /Remote control/ })).toBeInTheDocument();
  });

  test("says so when the device in the address does not exist", async () => {
    renderApp("/devices?id=nope", { signedInAs: "admin" });

    expect(await screen.findByText("This device no longer exists.")).toBeInTheDocument();
  });

  test("says a pending device waits for approval and approves it without touching its owner", async () => {
    const pending = db.devices.find((d) => d.pending_approval);
    if (!pending) throw new Error("the mock has no pending device");
    const owner = pending.owner;
    const { drawer, user } = await openDrawer(`/devices?id=${pending.id}`, /./);

    const notice = await within(drawer).findByRole("region", { name: "Waiting for approval" });
    expect(within(notice).getByText(/nobody can connect to it/)).toBeInTheDocument();
    expect(within(drawer).getAllByText("Pending approval").length).toBeGreaterThan(0);

    await user.click(within(notice).getByRole("button", { name: "Approve" }));

    expect(await screen.findByText(/approved$/)).toBeInTheDocument();
    await waitFor(() =>
      expect(
        within(drawer).queryByRole("region", { name: "Waiting for approval" }),
      ).not.toBeInTheDocument(),
    );
    expect(within(drawer).queryByText("Pending approval")).not.toBeInTheDocument();
    const stored = db.devices.find((d) => d.id === pending.id);
    expect(stored?.pending_approval).toBe(false);
    expect(stored?.owner).toEqual(owner);
  });

  test("keeps the notice and shows the reason when approving fails", async () => {
    const pending = db.devices.find((d) => d.pending_approval);
    if (!pending) throw new Error("the mock has no pending device");
    const { server } = await import("../mocks/node");
    const { http, HttpResponse } = await import("msw");
    server.use(
      http.post("/api/v1/devices/:id/approve", () =>
        HttpResponse.json({ error: { code: "forbidden", message: "no" } }, { status: 403 }),
      ),
    );
    const { drawer, user } = await openDrawer(`/devices?id=${pending.id}`, /./);

    const notice = await within(drawer).findByRole("region", { name: "Waiting for approval" });
    await user.click(within(notice).getByRole("button", { name: "Approve" }));

    expect(await within(notice).findByRole("alert")).toBeInTheDocument();
    expect(within(notice).getByRole("button", { name: "Approve" })).toBeEnabled();
    expect(db.devices.find((d) => d.id === pending.id)?.pending_approval).toBe(true);
  });

  test("shows no approval notice for a device that is not waiting", async () => {
    const { drawer } = await openDrawer(`/devices?id=${ALEX_DESK}`, "Alex's desk");

    await within(drawer).findByText("alex-workstation");
    expect(within(drawer).queryByText("Waiting for approval")).not.toBeInTheDocument();
    expect(within(drawer).queryByRole("button", { name: "Approve" })).not.toBeInTheDocument();
  });

  test("shows the approval notice in Chinese", async () => {
    const pending = db.devices.find((d) => d.pending_approval);
    if (!pending) throw new Error("the mock has no pending device");
    renderApp(`/devices?id=${pending.id}`, { signedInAs: "admin", locale: "zh" });

    const drawer = await screen.findByRole("dialog");
    const notice = await within(drawer).findByRole("region", { name: "等待批准" });
    expect(within(notice).getByRole("button", { name: "批准" })).toBeInTheDocument();
    expect(within(drawer).getAllByText("待批准").length).toBeGreaterThan(0);
  });

  test("shows the Chinese copy", async () => {
    renderApp(`/devices?id=${ALEX_DESK}`, { signedInAs: "admin", locale: "zh" });

    const drawer = await screen.findByRole("dialog", { name: "Alex's desk" });
    expect(within(drawer).getByRole("link", { name: /远程控制/ })).toBeInTheDocument();
    expect(
      within(drawer).getByText("仍需要设备密码或对方确认", { exact: false }),
    ).toBeInTheDocument();
    expect(await within(drawer).findByRole("heading", { name: "会话" })).toBeInTheDocument();
  });

  test("lists the live session of the device and the earlier ones without repeating it", async () => {
    const live = liveSession();
    const { drawer } = await openDrawer(`/devices?id=${live.device_id}`, /./);

    const liveList = await within(drawer).findByRole("list", { name: "Live now" });
    expect(within(liveList).getAllByRole("listitem")).toHaveLength(
      db.sessions.filter((s) => !s.ended_at && s.device_id === live.device_id).length,
    );

    const earlier = db.audit.filter(
      (e) =>
        e.type === "session_start" &&
        e.device_id === live.device_id &&
        e.detail.session_id !== live.id &&
        !db.sessions.some((s) => !s.ended_at && s.id === e.detail.session_id),
    );
    if (earlier.length === 0) {
      expect(within(drawer).getByText(/No sessions recorded/)).toBeInTheDocument();
    } else {
      const recent = await within(drawer).findByRole("list", { name: "Recent sessions" });
      expect(within(recent).getAllByRole("listitem")).toHaveLength(Math.min(5, earlier.length));
    }
  });

  test("ends a live session only after confirmation", async () => {
    const live = liveSession();
    const { drawer, user } = await openDrawer(`/devices?id=${live.device_id}`, /./);

    await user.click(await within(drawer).findByRole("button", { name: "End session" }));
    const confirm = await screen.findByRole("dialog", { name: "End this session?" });
    expect(db.sessions.find((s) => s.id === live.id)?.ended_at).toBeNull();

    await user.click(within(confirm).getByRole("button", { name: "Cancel" }));
    expect(db.sessions.find((s) => s.id === live.id)?.ended_at).toBeNull();

    await user.click(
      within(drawer).getAllByRole("button", { name: "End session" })[0] as HTMLElement,
    );
    const again = await screen.findByRole("dialog", { name: "End this session?" });
    await user.click(within(again).getByRole("button", { name: "End session" }));

    await waitFor(() => expect(db.sessions.find((s) => s.id === live.id)?.ended_at).toBeTruthy());
    expect(await within(drawer).findByText("No live sessions on this device.")).toBeInTheDocument();
  });

  test("asks before moving a device to another group", async () => {
    const { drawer, user } = await openDrawer(`/devices?id=${ALEX_DESK}`, "Alex's desk");

    await user.selectOptions(await within(drawer).findByLabelText("Group"), "Field support");
    await user.click(within(drawer).getByRole("button", { name: "Save changes" }));

    const confirm = await screen.findByRole("dialog", { name: "Save changes to this device?" });
    expect(within(confirm).getByText("Group: Engineering → Field support")).toBeInTheDocument();
    await user.click(within(confirm).getByRole("button", { name: "Cancel" }));
    expect(db.devices.find((d) => d.id === ALEX_DESK)?.group_id).toBe("g_eng");

    await user.click(within(drawer).getByRole("button", { name: "Save changes" }));
    const again = await screen.findByRole("dialog", { name: "Save changes to this device?" });
    await user.click(within(again).getByRole("button", { name: "Confirm and save" }));

    await waitFor(() => expect(again).not.toBeInTheDocument());
    expect(db.devices.find((d) => d.id === ALEX_DESK)?.group_id).toBe("g_field");
  });

  test("asks before disconnecting every session", async () => {
    const live = liveSession();
    const { drawer, user } = await openDrawer(`/devices?id=${live.device_id}`, /./);

    await user.click(await within(drawer).findByRole("button", { name: "Disconnect sessions" }));
    const confirm = await screen.findByRole("dialog", { name: "Disconnect all sessions?" });
    expect(db.sessions.find((s) => s.id === live.id)?.ended_at).toBeNull();

    await user.click(within(confirm).getByRole("button", { name: "Disconnect sessions" }));
    await waitFor(() => expect(confirm).not.toBeInTheDocument());
    expect(db.sessions.find((s) => s.id === live.id)?.ended_at).toBeTruthy();
  });
});

describe("one drawer from every page", () => {
  test("the audit log opens it in place and closing keeps the filters", async () => {
    const { history } = renderApp("/audit?type=session_start", { signedInAs: "admin" });
    const user = userEvent.setup();

    const table = await screen.findByRole("table", { name: "Audit log" });
    const link = (await within(table).findAllByRole("link", { name: /^a\d+$/ }))[0];
    if (!link) throw new Error("no device link in the audit log");
    const id = link.textContent ?? "";
    await user.click(link);

    await screen.findByRole("dialog");
    expect(history.location.pathname).toBe("/audit");
    const opened = new URLSearchParams(history.location.search);
    expect(opened.get("id")).toBe(id);
    expect(opened.get("type")).toBe("session_start");

    await user.keyboard("{Escape}");
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expect(history.location.pathname).toBe("/audit");
    const closed = new URLSearchParams(history.location.search);
    expect(closed.has("id")).toBe(false);
    expect(closed.get("type")).toBe("session_start");
  });

  test("the sessions page opens it from a device name", async () => {
    const live = liveSession();
    const device = db.devices.find((d) => d.id === live.device_id);
    if (!device) throw new Error("live session without a device");
    const { history } = renderApp("/sessions", { signedInAs: "admin" });
    const user = userEvent.setup();

    const table = await screen.findByRole("table", { name: "Active" });
    const label = device.alias?.trim() || device.name;
    await user.click(await within(table).findByRole("link", { name: label }));

    expect(await screen.findByRole("dialog", { name: label })).toBeInTheDocument();
    expect(history.location.pathname).toBe("/sessions");
    expect(new URLSearchParams(history.location.search).get("id")).toBe(device.id);
  });

  test("the audit detail dialog hands over to the drawer", async () => {
    renderApp("/audit?type=session_start", { signedInAs: "admin" });
    const user = userEvent.setup();

    const table = await screen.findByRole("table", { name: "Audit log" });
    await within(table).findAllByRole("link", { name: /^a\d+$/ });
    const row = within(table).getAllByRole("row")[1] as HTMLElement;
    await user.click(within(row).getAllByRole("button")[0] as HTMLElement);
    const detail = await screen.findByRole("dialog");
    await user.click(within(detail).getByRole("link", { name: /^a\d+$/ }));

    await waitFor(() => expect(screen.getAllByRole("dialog")).toHaveLength(1));
    expect(await screen.findByRole("heading", { name: "Sessions" })).toBeInTheDocument();
  });
});
