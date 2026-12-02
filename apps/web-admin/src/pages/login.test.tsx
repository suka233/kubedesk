import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { TOKEN_KEY } from "../app/auth";
import { db } from "../mocks/db";
import { DEMO_ACCOUNT } from "../mocks/demo-account";
import { renderApp } from "../test/render";

async function fillCredentials(username: string, password: string) {
  const user = userEvent.setup();
  await user.type(await screen.findByLabelText("Username"), username);
  await user.type(screen.getByLabelText("Password"), password);
  await user.click(screen.getByRole("button", { name: "Sign in" }));
  return user;
}

describe("sign in", () => {
  test("shows an error for a wrong password and stays on the page", async () => {
    renderApp("/login");
    await fillCredentials("mei.lin", "not-the-password");

    expect(await screen.findByRole("alert")).toHaveTextContent("Incorrect username or password.");
    expect(localStorage.getItem(TOKEN_KEY)).toBeNull();
  });

  test("signs in an admin without two-step verification", async () => {
    const { history } = renderApp("/login");
    await fillCredentials("mei.lin", DEMO_ACCOUNT.password);

    expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();
    expect(history.location.pathname).toBe("/");
    expect(localStorage.getItem(TOKEN_KEY)).toContain("refresh_token");
  });

  test("asks for a verification code, then signs in", async () => {
    const { history } = renderApp("/login?redirect=%2Fgroups");
    const user = await fillCredentials(DEMO_ACCOUNT.username, DEMO_ACCOUNT.password);

    expect(
      await screen.findByRole("heading", { name: "Two-step verification" }),
    ).toBeInTheDocument();
    await user.type(screen.getByLabelText("Verification code"), DEMO_ACCOUNT.totp);

    // The code submits itself on the sixth digit and lands on the page the user came for.
    expect(await screen.findAllByRole("heading", { name: "Groups" })).not.toHaveLength(0);
    expect(history.location.pathname).toBe("/groups");
  });

  test("rejects a wrong verification code and lets the user retry", async () => {
    renderApp("/login");
    const user = await fillCredentials(DEMO_ACCOUNT.username, DEMO_ACCOUNT.password);
    await screen.findByRole("heading", { name: "Two-step verification" });

    await user.type(screen.getByLabelText("Verification code"), "000000");
    expect(await screen.findByRole("alert")).toHaveTextContent("That code is not valid");
    await waitFor(() => expect(screen.getByLabelText("Verification code")).toHaveValue(""));
  });

  test("turns away an account that is not an administrator", async () => {
    renderApp("/login");
    await fillCredentials("alex.k", DEMO_ACCOUNT.password);

    expect(await screen.findByRole("alert")).toHaveTextContent("not an administrator");
    expect(localStorage.getItem(TOKEN_KEY)).toBeNull();
  });

  test("explains how to create the first administrator on a fresh server", async () => {
    db.needsAdmin = true;
    renderApp("/login");

    expect(
      await screen.findByRole("heading", { name: "Create the first administrator" }),
    ).toBeInTheDocument();
    expect(screen.getByText(/admin create --username/)).toBeInTheDocument();
    expect(screen.queryByLabelText("Password")).not.toBeInTheDocument();

    db.needsAdmin = false;
    await userEvent.setup().click(screen.getByRole("button", { name: /check again/ }));
    expect(await screen.findByRole("heading", { name: "Sign in to KubeDesk" })).toBeInTheDocument();
  });
});
