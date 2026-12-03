import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { db } from "../mocks/db";
import { renderApp } from "../test/render";

/** The overview's "direct, relayed" line for the sessions that are live right now. */
function liveSummary(): string {
  const live = db.sessions.filter((s) => !s.ended_at);
  const relayed = live.filter((s) => s.path === "relay").length;
  return `${live.length - relayed} direct, ${relayed} relayed`;
}

function liveCount(): number {
  return db.sessions.filter((s) => !s.ended_at).length;
}

/** Rows of the active-sessions table, header excluded. Throws until the table has rendered. */
function activeRows(): HTMLElement[] {
  const table = screen.getByRole("table", { name: "Active" });
  return within(table).getAllByRole("row").slice(1);
}

// The overview and the sessions page both read the live sessions, through different query shapes
// (a plain list, and pages of a list). They share one query cache, so each must keep its own entry.
describe("sessions and overview share one query cache", () => {
  test("opening Sessions after Overview lists the live sessions", async () => {
    const user = userEvent.setup();
    renderApp("/", { signedInAs: "admin" });
    await screen.findByText(liveSummary());

    await user.click(screen.getByRole("link", { name: "Sessions" }));

    await waitFor(() => expect(activeRows()).toHaveLength(liveCount()));
  });

  test("opening Overview after Sessions still counts the live sessions", async () => {
    const user = userEvent.setup();
    renderApp("/sessions", { signedInAs: "admin" });
    await waitFor(() => expect(activeRows()).toHaveLength(liveCount()));

    await user.click(screen.getByRole("link", { name: "Overview" }));

    expect(await screen.findByText(liveSummary())).toBeInTheDocument();
  });

  test("ending a session refreshes the overview that was loaded earlier", async () => {
    const user = userEvent.setup();
    renderApp("/", { signedInAs: "admin" });
    await screen.findByText(liveSummary());
    await user.click(screen.getByRole("link", { name: "Sessions" }));
    const before = liveCount();
    await waitFor(() => expect(activeRows()).toHaveLength(before));

    const [first] = activeRows();
    await user.click(within(first as HTMLElement).getByRole("button", { name: "End session" }));
    const confirm = await screen.findByRole("dialog", { name: "End this session?" });
    await user.click(within(confirm).getByRole("button", { name: "End session" }));
    await waitFor(() => expect(activeRows()).toHaveLength(before - 1));

    await user.click(screen.getByRole("link", { name: "Overview" }));
    expect(await screen.findByText(liveSummary())).toBeInTheDocument();
  });
});
