import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { db } from "../mocks/db";
import { DEMO_ACCOUNT } from "../mocks/demo-account";
import { renderApp } from "../test/render";

const REMINDER =
  "Two-step verification must be on before your phone can approve admin sign-ins from outside your network.";

describe("two-step reminder", () => {
  test("shows on every page for an administrator without two-step verification", async () => {
    renderApp("/devices", { signedInAs: "mei.lin" });

    const banner = await screen.findByRole("region", { name: "Two-step verification is off" });
    expect(within(banner).getByText(REMINDER)).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Devices" })).toBeInTheDocument();
  });

  test("is in Chinese too", async () => {
    renderApp("/devices", { signedInAs: "mei.lin", locale: "zh" });
    const banner = await screen.findByRole("region", { name: "尚未开启两步验证" });
    expect(
      within(banner).getByText("开启两步验证后，才能在外网用手机批准管理登录。"),
    ).toBeInTheDocument();
  });

  test("stays away when two-step verification is already on", async () => {
    renderApp("/devices", { signedInAs: "admin" });
    await screen.findByRole("heading", { name: "Devices" });
    expect(screen.queryByText(REMINDER)).not.toBeInTheDocument();
  });

  test("links to the page where it is turned on", async () => {
    const { history } = renderApp("/groups", { signedInAs: "mei.lin" });
    const banner = await screen.findByRole("region", { name: "Two-step verification is off" });

    await userEvent.setup().click(within(banner).getByRole("link", { name: "Turn it on" }));

    expect(await screen.findByRole("heading", { name: "Account security" })).toBeInTheDocument();
    expect(history.location.pathname).toBe("/security");
    // Already there, so the banner no longer needs the link.
    expect(screen.getByRole("region", { name: "Two-step verification is off" })).toBeVisible();
    expect(screen.queryByRole("link", { name: "Turn it on" })).not.toBeInTheDocument();
  });
});

describe("turning on two-step verification", () => {
  async function openSetup() {
    renderApp("/security", { signedInAs: "mei.lin" });
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Turn on" }));
    const dialog = await screen.findByRole("dialog", { name: "Turn on two-step verification" });
    await within(dialog).findByRole("img", { name: "Authenticator setup QR code" });
    return { user, dialog };
  }

  test("shows the code to scan and the key to type by hand", async () => {
    const { dialog } = await openSetup();
    expect(within(dialog).getByText("JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP")).toBeInTheDocument();
    expect(within(dialog).getByRole("button", { name: "Verify and turn on" })).toBeDisabled();
  });

  test("a wrong code is refused and can be tried again", async () => {
    const { user, dialog } = await openSetup();
    await user.type(within(dialog).getByLabelText(/Enter the 6-digit code/), "000000");
    await user.click(within(dialog).getByRole("button", { name: "Verify and turn on" }));

    expect(await within(dialog).findByRole("alert")).toHaveTextContent("That code is not valid");
    expect(within(dialog).getByLabelText(/Enter the 6-digit code/)).toHaveValue("");
    expect(db.users.find((u) => u.username === "mei.lin")?.totp_enabled).toBe(false);
  });

  test("the right code turns it on and the reminder goes away", async () => {
    const { user, dialog } = await openSetup();
    await user.type(within(dialog).getByLabelText(/Enter the 6-digit code/), DEMO_ACCOUNT.totp);
    await user.click(within(dialog).getByRole("button", { name: "Verify and turn on" }));

    expect(await screen.findByText("Two-step verification is on.")).toBeInTheDocument();
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expect(screen.queryByText(REMINDER)).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Turn on" })).not.toBeInTheDocument();
    expect(screen.getByText("On")).toBeInTheDocument();
    expect(db.users.find((u) => u.username === "mei.lin")?.totp_enabled).toBe(true);
  });
});
