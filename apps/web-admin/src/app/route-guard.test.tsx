import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { renderApp } from "../test/render";
import { TOKEN_KEY } from "./auth";

describe("route guard", () => {
  test("sends an anonymous visitor to the sign-in page and remembers where they were going", async () => {
    const { history } = renderApp("/devices");

    expect(await screen.findByRole("heading", { name: "Sign in to KubeDesk" })).toBeInTheDocument();
    expect(history.location.pathname).toBe("/login");
    expect(new URLSearchParams(history.location.search).get("redirect")).toBe("/devices");
  });

  test("lets a signed-in admin through", async () => {
    renderApp("/devices", { signedInAs: "admin" });

    expect(await screen.findByRole("heading", { name: "Devices" })).toBeInTheDocument();
    expect(await screen.findByText("Alex's desk")).toBeInTheDocument();
  });

  test("keeps a signed-in admin away from the sign-in page", async () => {
    const { history } = renderApp("/login", { signedInAs: "admin" });

    expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();
    expect(history.location.pathname).toBe("/");
  });

  test("refreshes an expired access token instead of signing the admin out", async () => {
    const { history } = renderApp("/groups", { signedInAs: "admin", expiredAccessToken: true });

    expect(await screen.findAllByRole("heading", { name: "Groups" })).not.toHaveLength(0);
    expect(history.location.pathname).toBe("/groups");
    expect(localStorage.getItem(TOKEN_KEY)).not.toContain("expired");
  });

  test("rejects a signed-in account that is not an administrator", async () => {
    const { history } = renderApp("/devices", { signedInAs: "alex.k" });

    expect(await screen.findByRole("heading", { name: "Sign in to KubeDesk" })).toBeInTheDocument();
    await waitFor(() => expect(localStorage.getItem(TOKEN_KEY)).toBeNull());
    expect(history.location.pathname).toBe("/login");
  });

  test("signing out lands on a clean sign-in address, not a chain of redirects", async () => {
    const { history } = renderApp("/devices", { signedInAs: "admin" });
    await screen.findByRole("heading", { name: "Devices" });

    await userEvent
      .setup()
      .click(screen.getAllByRole("button", { name: "Sign out" })[0] as HTMLElement);

    expect(await screen.findByLabelText("Password")).toBeInTheDocument();
    expect(history.location.pathname).toBe("/login");
    // The address to return to is the page they left, and it does not grow.
    expect(history.location.search.length).toBeLessThan(40);
  });
});
