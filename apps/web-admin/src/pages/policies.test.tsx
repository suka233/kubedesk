import { NEARBY_PERMISSION_KEYS, PERMISSION_KEYS } from "@kubedesk/api-client";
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
    expect(screen.getAllByRole("switch")).toHaveLength(
      PERMISSION_KEYS.length + NEARBY_PERMISSION_KEYS.length + 4,
    );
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

  describe("nearby devices", () => {
    const labels = ["Send casts", "Receive casts", "Second screen", "Keyboard and mouse sharing"];

    test("four switches with their explanations, on by default, in a section of their own", async () => {
      renderApp("/policies", { signedInAs: "admin" });

      const heading = await screen.findByRole("heading", { name: "Nearby devices" });
      const card = heading.closest("section, div.rounded-lg") as HTMLElement;
      expect(within(card).getAllByRole("switch")).toHaveLength(NEARBY_PERMISSION_KEYS.length);
      for (const label of labels) {
        expect(within(card).getByRole("switch", { name: label })).toBeChecked();
      }
      expect(
        screen.getByText("Let the device show its screen on another device nearby."),
      ).toBeInTheDocument();
      expect(
        screen.getByText(
          "Let the device take part in using one keyboard and mouse across several computers.",
        ),
      ).toBeInTheDocument();
      // They are not among the permissions of a controller.
      expect(db.globalPolicy.permissions).toMatchObject({
        cast_send: true,
        cast_receive: true,
        second_screen: true,
        kvm: true,
      });
    });

    test("each one can be turned off globally and is saved, the others staying as they were", async () => {
      renderApp("/policies", { signedInAs: "admin" });
      const user = userEvent.setup();

      await user.click(await screen.findByRole("switch", { name: "Send casts" }));
      await user.click(screen.getByRole("switch", { name: "Keyboard and mouse sharing" }));
      expect(screen.getByText("You have unsaved changes")).toBeInTheDocument();
      await user.click(screen.getByRole("button", { name: "Save" }));
      expect(await screen.findByText(/Policy saved/)).toBeInTheDocument();

      expect(db.globalPolicy.permissions).toMatchObject({
        cast_send: false,
        cast_receive: true,
        second_screen: true,
        kvm: false,
      });
      expect(screen.getByRole("switch", { name: "Send casts" })).not.toBeChecked();
      expect(screen.getByRole("switch", { name: "Receive casts" })).toBeChecked();
    });

    test("a group override is flagged where it differs, and the count includes these switches", async () => {
      renderApp("/policies?scope=g_hq", { signedInAs: "admin" });
      const user = userEvent.setup();

      await user.click(await screen.findByRole("button", { name: "Create override" }));
      const secondScreen = await screen.findByRole("switch", { name: /Second screen/ });
      const receive = screen.getByRole("switch", { name: /Receive casts/ });
      // An override starts as a copy of the global policy: nothing is flagged yet.
      expect(screen.queryByText("Differs from global")).not.toBeInTheDocument();

      await user.click(secondScreen);
      await user.click(receive);
      for (const control of [secondScreen, receive]) {
        expect(
          within(control.closest("div.flex") as HTMLElement).getByText("Differs from global"),
        ).toBeInTheDocument();
      }
      expect(screen.getAllByText("Differs from global")).toHaveLength(2);

      await user.click(screen.getByRole("button", { name: "Save" }));
      await waitFor(() => expect(db.groupPolicies.g_hq?.permissions.second_screen).toBe(false));
      expect(db.groupPolicies.g_hq?.permissions.cast_receive).toBe(false);
      expect(db.groupPolicies.g_hq?.permissions.cast_send).toBe(true);
      // The global policy is not touched by a group's override.
      expect(db.globalPolicy.permissions.second_screen).toBe(true);
      expect(
        await screen.findByText(/2 settings differ from the global policy/),
      ).toBeInTheDocument();
    });

    test("an existing override that differs only here is counted and flagged", async () => {
      db.groupPolicies.g_eng = {
        ...structuredClone(db.globalPolicy),
        permissions: { ...db.globalPolicy.permissions, kvm: false },
      };
      renderApp("/policies?scope=g_eng", { signedInAs: "admin" });

      // The marker is part of the label, so the name is matched loosely.
      const kvm = await screen.findByRole("switch", { name: /Keyboard and mouse sharing/ });
      expect(kvm).not.toBeChecked();
      expect(
        within(kvm.closest("div.flex") as HTMLElement).getByText("Differs from global"),
      ).toBeInTheDocument();
      expect(
        await screen.findByText(/1 settings differ from the global policy/),
      ).toBeInTheDocument();
    });

    test("they read in Chinese", async () => {
      renderApp("/policies", { signedInAs: "admin", locale: "zh" });
      expect(await screen.findByRole("heading", { name: "附近设备" })).toBeInTheDocument();
      for (const label of ["发起投屏", "接收投屏", "副屏", "键鼠跨屏"]) {
        expect(screen.getByRole("switch", { name: label })).toBeChecked();
      }
      expect(screen.getByText("允许这台设备显示其他设备投来的屏幕。")).toBeInTheDocument();
    });
  });
});
