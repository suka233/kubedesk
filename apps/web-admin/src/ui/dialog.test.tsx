import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test, vi } from "vitest";
import { I18nProvider } from "../i18n";
import { ConfirmDialog } from "./dialog";

function renderDialog(onConfirm: () => Promise<unknown>, confirmText?: string) {
  const onOpenChange = vi.fn();
  render(
    <I18nProvider initial="en">
      <ConfirmDialog
        open
        onOpenChange={onOpenChange}
        title="Delete it?"
        description="This cannot be undone."
        confirmLabel="Delete"
        confirmText={confirmText}
        onConfirm={onConfirm}
      />
    </I18nProvider>,
  );
  return onOpenChange;
}

describe("ConfirmDialog", () => {
  test("runs the action and closes on success", async () => {
    const onConfirm = vi.fn(async () => undefined);
    const onOpenChange = renderDialog(onConfirm);

    await userEvent.setup().click(screen.getByRole("button", { name: "Delete" }));

    expect(onConfirm).toHaveBeenCalledOnce();
    expect(onOpenChange).toHaveBeenCalledWith(false);
  });

  test("stays open and shows the error when the action fails", async () => {
    const onConfirm = vi.fn(async () => {
      throw new Error("nope");
    });
    const onOpenChange = renderDialog(onConfirm);

    await userEvent.setup().click(screen.getByRole("button", { name: "Delete" }));

    expect(await screen.findByRole("alert")).toBeInTheDocument();
    expect(onOpenChange).not.toHaveBeenCalledWith(false);
  });

  test("demands the exact confirmation text when asked to", async () => {
    const onConfirm = vi.fn(async () => undefined);
    renderDialog(onConfirm, "a12345678");
    const user = userEvent.setup();
    const button = screen.getByRole("button", { name: "Delete" });

    expect(button).toBeDisabled();
    await user.type(screen.getByLabelText("Type a12345678 to confirm"), "a1234567");
    expect(button).toBeDisabled();
    await user.type(screen.getByLabelText("Type a12345678 to confirm"), "8");
    expect(button).toBeEnabled();
  });
});
