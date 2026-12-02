import { screen, within } from "@testing-library/react";
import { describe, expect, test } from "vitest";
import { renderApp } from "../test/render";

describe("device registration setting", () => {
  test("says approval only covers devices that register after it is turned on", async () => {
    renderApp("/settings", { signedInAs: "admin" });

    const approval = await screen.findByRole("radio", { name: /Approval required/ });
    const card = approval.closest("label");
    if (!card) throw new Error("the approval option has no label");
    expect(
      within(card).getByText(/Only devices that register after this is on/),
    ).toBeInTheDocument();
    expect(
      within(card).getByText(/Devices already registered are not affected/),
    ).toBeInTheDocument();
    expect(within(card).getByText(/Approve pending ones in the device list/)).toBeInTheDocument();
  });

  test("says the same in Chinese", async () => {
    renderApp("/settings", { signedInAs: "admin", locale: "zh" });

    const approval = await screen.findByRole("radio", { name: /需要审批/ });
    const card = approval.closest("label");
    if (!card) throw new Error("the approval option has no label");
    expect(within(card).getByText(/只影响开启后新注册的设备/)).toBeInTheDocument();
    expect(within(card).getByText(/已有设备不受影响/)).toBeInTheDocument();
    expect(within(card).getByText(/待批准的设备在设备列表里批准/)).toBeInTheDocument();
  });
});
