import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { db } from "../mocks/db";
import { renderApp } from "../test/render";

describe("agent tokens", () => {
  test("shows the new token once and only lets the admin continue after acknowledging it", async () => {
    renderApp("/agent-tokens", { signedInAs: "admin" });
    const user = userEvent.setup();
    await screen.findByText("CI automation");

    await user.click(screen.getByRole("button", { name: "New token" }));
    const form = await screen.findByRole("dialog", { name: "New agent token" });
    await user.type(within(form).getByLabelText(/^Name/), "Release bot");
    await user.click(within(form).getByRole("button", { name: "Create" }));

    const reveal = await screen.findByRole("dialog", { name: "Copy your new token" });
    const token = within(reveal).getByText(/^kdat_/);
    expect(token).toBeInTheDocument();
    expect(within(reveal).getByText(/only time/)).toBeInTheDocument();

    // Escape does not dismiss it, and "Done" stays disabled until the user confirms.
    await user.keyboard("{Escape}");
    expect(screen.getByRole("dialog", { name: "Copy your new token" })).toBeInTheDocument();
    const done = within(reveal).getByRole("button", { name: "Done" });
    expect(done).toBeDisabled();

    await user.click(within(reveal).getByRole("checkbox"));
    await user.click(done);

    await waitFor(() => expect(screen.queryByText(/^kdat_/)).not.toBeInTheDocument());
    expect(await screen.findByText("Release bot")).toBeInTheDocument();
    expect(db.agentTokens.some((t) => t.name === "Release bot")).toBe(true);
  });

  test("revokes a token after confirmation", async () => {
    renderApp("/agent-tokens", { signedInAs: "admin" });
    const user = userEvent.setup();
    await screen.findByText("Inventory sync");

    await user.click(screen.getByRole("button", { name: "Revoke token: Inventory sync" }));
    const confirm = await screen.findByRole("dialog", { name: "Revoke this token?" });
    expect(db.agentTokens.some((t) => t.name === "Inventory sync")).toBe(true);
    await user.click(within(confirm).getByRole("button", { name: "Revoke token" }));

    // The mock changes its data before it answers, so wait for the dialog, not the data.
    await waitFor(() => expect(confirm).not.toBeInTheDocument());
    expect(db.agentTokens.some((t) => t.name === "Inventory sync")).toBe(false);
  });
});
