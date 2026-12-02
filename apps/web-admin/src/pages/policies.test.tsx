import { PERMISSION_KEYS } from "@kubedesk/api-client";
import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { db } from "../mocks/db";
import { renderApp } from "../test/render";

describe("policies", () => {
  test("reset removes the override and restores global inheritance", async () => {
    renderApp("/policies?scope=g_eng", { signedInAs: "admin" });
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Reset to global" }));
    await screen.findByRole("button", { name: "Create override" });
    expect(db.groupPolicies.g_eng).toBeUndefined();
  });
  test("explains every permission and saves a global change", async () => {
    renderApp("/policies", { signedInAs: "admin" });
    const user = userEvent.setup();

    const terminal = await screen.findByRole("switch", { name: "Terminal" });
    expect(screen.getByText("Open a remote command-line shell on the device.")).toBeInTheDocument();
    const voice = screen.getByRole("switch", { name: "Voice calls" });
    const camera = screen.getByRole("switch", { name: "Camera" });
    expect(screen.getAllByRole("switch")).toHaveLength(PERMISSION_KEYS.length + 3);
    expect(terminal).not.toBeChecked();
    expect(voice).not.toBeChecked();
    expect(camera).not.toBeChecked();
    expect(screen.queryByText("You have unsaved changes")).not.toBeInTheDocument();

    await user.click(terminal);
    await user.click(voice);
    await user.click(camera);
    expect(terminal).toBeChecked();
    expect(screen.getByText("You have unsaved changes")).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: "Save" }));
    expect(await screen.findByText(/Policy saved/)).toBeInTheDocument();
    expect(db.globalPolicy.permissions.terminal).toBe(true);
    expect(db.globalPolicy.permissions.voice).toBe(true);
    expect(db.globalPolicy.permissions.camera).toBe(true);
  });

  test("lets a group start an override from the global policy", async () => {
    renderApp("/policies?scope=g_hq", { signedInAs: "admin" });
    const user = userEvent.setup();

    await user.click(await screen.findByRole("button", { name: "Create override" }));
    const clipboard = await screen.findByRole("switch", { name: /Clipboard/ });
    await user.click(clipboard);
    expect(
      within(clipboard.closest("div.flex") as HTMLElement).getByText("Differs from global"),
    ).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(db.groupPolicies.g_hq?.permissions.clipboard).toBe(false));
  });
});
