import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { db } from "../mocks/db";
import { renderApp } from "../test/render";

/** Device names in the order the table currently shows them. */
function visibleDevices(): string[] {
  const table = screen.getByRole("table", { name: "Devices" });
  return within(table)
    .getAllByRole("row")
    .slice(1)
    .map((row) => within(row).getAllByRole("link")[0]?.textContent ?? "");
}

async function openDevices() {
  renderApp("/devices", { signedInAs: "admin" });
  await screen.findByText("Alex's desk");
  return userEvent.setup();
}

describe("device list", () => {
  test("lists every registered device, sorted by name", async () => {
    await openDevices();

    const names = visibleDevices();
    expect(names).toHaveLength(db.devices.length);
    expect(names).toEqual([...names].sort((a, b) => a.localeCompare(b)));
  });

  test("filters by the search text and can be cleared", async () => {
    const user = await openDevices();

    await user.type(screen.getByRole("searchbox", { name: "Search" }), "scanner");

    await waitFor(() => expect(visibleDevices()).toEqual(["Dock A scanner", "Dock A scanner 2"]));

    await user.click(screen.getByRole("button", { name: "Clear filters" }));
    await waitFor(() => expect(visibleDevices()).toHaveLength(db.devices.length));
  });

  test("filters by online status", async () => {
    const user = await openDevices();

    await user.selectOptions(screen.getByRole("combobox", { name: "Status" }), "offline");

    await waitFor(() => {
      const names = visibleDevices();
      expect(names).toContain("build-linux-03");
      expect(names).not.toContain("Alex's desk");
      expect(names).toHaveLength(db.devices.filter((d) => !d.online).length);
    });
  });

  test("marks the devices that wait for approval", async () => {
    await openDevices();

    const table = screen.getByRole("table", { name: "Devices" });
    const pendingRow = within(table).getByRole("link", { name: "QA Windows VM" }).closest("tr");
    const approvedRow = within(table).getByRole("link", { name: "Alex's desk" }).closest("tr");
    if (!pendingRow || !approvedRow) throw new Error("missing device rows");

    expect(within(pendingRow).getByText("Pending approval")).toBeInTheDocument();
    expect(within(approvedRow).queryByText("Pending approval")).not.toBeInTheDocument();
    expect(within(table).getAllByText("Pending approval")).toHaveLength(
      db.devices.filter((d) => d.pending_approval).length,
    );
  });

  test("filters down to the devices waiting for approval and can be cleared", async () => {
    const user = await openDevices();

    await user.selectOptions(
      screen.getByRole("combobox", { name: "Approval" }),
      "Pending approval",
    );

    await waitFor(() =>
      expect(visibleDevices()).toEqual(
        db.devices
          .filter((d) => d.pending_approval)
          .map((d) => d.alias || d.name)
          .sort((a, b) => a.localeCompare(b)),
      ),
    );

    await user.click(screen.getByRole("button", { name: "Clear filters" }));
    await waitFor(() => expect(visibleDevices()).toHaveLength(db.devices.length));
    expect(screen.getByRole("combobox", { name: "Approval" })).toHaveValue("");
  });

  test("starts on the pending filter when the address asks for it", async () => {
    renderApp("/devices?approval=pending", { signedInAs: "admin" });

    await waitFor(() =>
      expect(visibleDevices()).toHaveLength(db.devices.filter((d) => d.pending_approval).length),
    );
    expect(screen.getByRole("combobox", { name: "Approval" })).toHaveValue("pending");
  });

  test("filters by group", async () => {
    const user = await openDevices();

    await user.selectOptions(screen.getByRole("combobox", { name: "Group" }), "仓库终端");

    await waitFor(() =>
      expect(visibleDevices()).toHaveLength(db.devices.filter((d) => d.group_id === "g_wh").length),
    );
  });

  test("shows an empty state when nothing matches and offers a way out", async () => {
    const user = await openDevices();

    await user.type(screen.getByRole("searchbox", { name: "Search" }), "no-such-machine");

    expect(await screen.findByText("No devices match these filters")).toBeInTheDocument();
    const table = screen.getByRole("table", { name: "Devices" });
    await user.click(within(table).getByRole("button", { name: "Clear filters" }));
    await waitFor(() => expect(visibleDevices()).toHaveLength(db.devices.length));
  });

  test("sorts by a column when its header is clicked", async () => {
    const user = await openDevices();

    const header = screen.getByRole("columnheader", { name: /Status/ });
    await user.click(within(header).getByRole("button"));
    expect(header).toHaveAttribute("aria-sort", "ascending");
    // Online devices come first when sorting by status.
    const firstRow = within(screen.getByRole("table", { name: "Devices" })).getAllByRole("row")[1];
    expect(firstRow).toHaveTextContent("Online");

    await user.click(within(header).getByRole("button"));
    expect(header).toHaveAttribute("aria-sort", "descending");
  });

  test("shows a retryable error when the list cannot be loaded", async () => {
    const { server } = await import("../mocks/node");
    const { http, HttpResponse } = await import("msw");
    server.use(
      http.get("/api/v1/devices", () =>
        HttpResponse.json({ error: { code: "boom", message: "boom" } }, { status: 500 }),
      ),
    );
    renderApp("/devices", { signedInAs: "admin" });

    const alert = await screen.findByRole("alert");
    expect(alert).toHaveTextContent("Something went wrong");
    expect(within(alert).getByRole("button", { name: "Try again" })).toBeInTheDocument();
  });
});

describe("device details", () => {
  test("opens a drawer from the list and saves a new alias", async () => {
    const user = await openDevices();

    await user.click(screen.getByRole("link", { name: "Alex's desk" }));
    const drawer = await screen.findByRole("dialog", { name: "Alex's desk" });

    const alias = within(drawer).getByLabelText("Alias");
    await user.clear(alias);
    await user.type(alias, "Alex standing desk");
    await user.click(within(drawer).getByRole("button", { name: "Save changes" }));

    expect(await screen.findByText("Device updated")).toBeInTheDocument();
    expect(db.devices.find((d) => d.id === "a52660817")?.alias).toBe("Alex standing desk");
  });

  test("only unbinds after the device ID has been typed", async () => {
    const user = await openDevices();

    await user.click(screen.getByRole("link", { name: "Alex's desk" }));
    const drawer = await screen.findByRole("dialog", { name: "Alex's desk" });
    await user.click(within(drawer).getByRole("button", { name: "Unbind device" }));

    const confirm = await screen.findByRole("dialog", { name: "Unbind this device?" });
    const submit = within(confirm).getByRole("button", { name: "Unbind device" });
    expect(submit).toBeDisabled();

    await user.type(within(confirm).getByLabelText(/Type a52660817/), "a52660817");
    expect(submit).toBeEnabled();
    await user.click(submit);

    expect(await screen.findByText("Device unbound")).toBeInTheDocument();
    await waitFor(() => expect(drawer).not.toBeInTheDocument());
    expect(db.devices.some((d) => d.id === "a52660817")).toBe(false);
  });
});
