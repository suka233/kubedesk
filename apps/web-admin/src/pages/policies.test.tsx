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
    expect(screen.getAllByRole("switch")).toHaveLength(PERMISSION_KEYS.length + 4);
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
    expect(await screen.findByText(/Policy saved/)).toBeInTheDocument();
    expect(db.groupPolicies.g_hq?.permissions.clipboard).toBe(false);
  });

  test("scam warnings are on by default, explained, and can be turned off globally", async () => {
    renderApp("/policies", { signedInAs: "admin" });
    const user = userEvent.setup();

    const fraud = await screen.findByRole("switch", { name: "Scam warnings" });
    expect(fraud).toBeChecked();
    expect(screen.getByText(/keep Allow locked for 5 seconds/)).toBeInTheDocument();
    expect(db.globalPolicy.fraud_warnings).toBe(true);

    await user.click(fraud);
    expect(fraud).not.toBeChecked();
    await user.click(screen.getByRole("button", { name: "Save" }));
    expect(await screen.findByText(/Policy saved/)).toBeInTheDocument();
    expect(db.globalPolicy.fraud_warnings).toBe(false);
    // The rest of the policy is untouched.
    expect(db.globalPolicy.allow_password_auth).toBe(true);
  });

  test("a group override can turn scam warnings off and is flagged against the global policy", async () => {
    renderApp("/policies?scope=g_hq", { signedInAs: "admin" });
    const user = userEvent.setup();

    await user.click(await screen.findByRole("button", { name: "Create override" }));
    const fraud = await screen.findByRole("switch", { name: "Scam warnings" });
    // A new override starts as a copy of the global policy.
    expect(fraud).toBeChecked();
    await user.click(fraud);
    expect(
      within(fraud.closest("div.flex") as HTMLElement).getByText("Differs from global"),
    ).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: "Save" }));
    await waitFor(() => expect(db.groupPolicies.g_hq?.fraud_warnings).toBe(false));
    expect(db.globalPolicy.fraud_warnings).toBe(true);
    expect(await screen.findByText(/1 settings differ from the global policy/)).toBeInTheDocument();
  });

  test("scam warnings read in Chinese", async () => {
    renderApp("/policies", { signedInAs: "admin", locale: "zh" });
    expect(await screen.findByRole("switch", { name: "防诈骗提醒" })).toBeChecked();
    expect(screen.getByText(/“允许”要等 5 秒才能点/)).toBeInTheDocument();
  });
});
