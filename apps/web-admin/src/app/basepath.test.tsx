import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { DEMO_ACCOUNT } from "../mocks/demo-account";
import { renderApp } from "../test/render";

/** The console is hosted under `/admin`; every address it produces has to keep that prefix. */
const BASE = "/admin";

function expectUnderBase(history: { location: { pathname: string } }) {
  expect(history.location.pathname.startsWith(`${BASE}/`)).toBe(true);
}

describe("addresses under a base path", () => {
  test("opening and closing a device on the list keeps the base path", async () => {
    const { history } = renderApp(`${BASE}/devices`, { signedInAs: "admin", basepath: BASE });
    const user = userEvent.setup();

    await user.click(await screen.findByRole("link", { name: "Alex's desk" }));
    const drawer = await screen.findByRole("dialog", { name: "Alex's desk" });
    expect(history.location.pathname).toBe(`${BASE}/devices`);
    expect(new URLSearchParams(history.location.search).get("id")).toBe("a52660817");

    await user.click(within(drawer).getByRole("button", { name: "Close" }));
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expect(history.location.pathname).toBe(`${BASE}/devices`);
    expect(history.location.search).toBe("");
  });

  test("changing a filter keeps the base path", async () => {
    const { history } = renderApp(`${BASE}/devices`, { signedInAs: "admin", basepath: BASE });
    const user = userEvent.setup();
    await screen.findByText("Alex's desk");

    await user.selectOptions(screen.getByRole("combobox", { name: "Status" }), "offline");

    await waitFor(() =>
      expect(new URLSearchParams(history.location.search).get("status")).toBe("offline"),
    );
    expect(history.location.pathname).toBe(`${BASE}/devices`);
  });

  test("a device linked from the audit log opens in the drawer and closes without leaving the base path", async () => {
    const { history } = renderApp(`${BASE}/audit`, { signedInAs: "admin", basepath: BASE });
    const user = userEvent.setup();

    const table = await screen.findByRole("table", { name: "Audit log" });
    const link = (await within(table).findAllByRole("link", { name: /^[a-z]\d+/ }))[0];
    if (!link) throw new Error("no device link in the audit log");
    await user.click(link);

    await screen.findByRole("dialog");
    expectUnderBase(history);

    await user.keyboard("{Escape}");
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expectUnderBase(history);
  });

  test("filtering the audit log keeps the base path", async () => {
    const { history } = renderApp(`${BASE}/audit`, { signedInAs: "admin", basepath: BASE });
    const user = userEvent.setup();
    await screen.findByRole("table", { name: "Audit log" });

    await user.selectOptions(screen.getByRole("combobox", { name: "Event type" }), "login");

    await waitFor(() =>
      expect(new URLSearchParams(history.location.search).get("type")).toBe("login"),
    );
    expect(history.location.pathname).toBe(`${BASE}/audit`);
  });

  test("switching the sessions tab keeps the base path", async () => {
    const { history } = renderApp(`${BASE}/sessions`, { signedInAs: "admin", basepath: BASE });
    const user = userEvent.setup();

    await user.click(await screen.findByRole("tab", { name: "History" }));

    await waitFor(() =>
      expect(new URLSearchParams(history.location.search).get("tab")).toBe("history"),
    );
    expect(history.location.pathname).toBe(`${BASE}/sessions`);
  });

  test("opening a device from the sessions page and closing it stays on that page", async () => {
    const { history } = renderApp(`${BASE}/sessions`, { signedInAs: "admin", basepath: BASE });
    const user = userEvent.setup();

    const table = await screen.findByRole("table", { name: "Active" });
    const link = (await within(table).findAllByRole("link"))[0];
    if (!link) throw new Error("no device link on the sessions page");
    await user.click(link);

    await screen.findByRole("dialog");
    expect(history.location.pathname).toBe(`${BASE}/sessions`);
    expect(new URLSearchParams(history.location.search).has("id")).toBe(true);

    await user.keyboard("{Escape}");
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expect(history.location.pathname).toBe(`${BASE}/sessions`);
    expect(history.location.search).toBe("");
  });

  test("picking a policy scope keeps the base path", async () => {
    const { history } = renderApp(`${BASE}/policies`, { signedInAs: "admin", basepath: BASE });
    const user = userEvent.setup();

    await user.click(await screen.findByRole("button", { name: /Engineering/ }));

    await waitFor(() =>
      expect(new URLSearchParams(history.location.search).get("scope")).toBe("g_eng"),
    );
    expect(history.location.pathname).toBe(`${BASE}/policies`);

    await user.click(screen.getByRole("button", { name: /Global/ }));
    await waitFor(() => expect(history.location.search).toBe(""));
    expect(history.location.pathname).toBe(`${BASE}/policies`);
  });

  test("picking an address book keeps the base path", async () => {
    const { history } = renderApp(`${BASE}/address-books`, {
      signedInAs: "admin",
      basepath: BASE,
    });
    const user = userEvent.setup();

    await user.click(await screen.findByRole("button", { name: /Support team/ }));

    await waitFor(() =>
      expect(new URLSearchParams(history.location.search).get("book")).toBe("ab_2"),
    );
    expect(history.location.pathname).toBe(`${BASE}/address-books`);
  });

  test("signing in lands back on the page that was asked for, under the base path", async () => {
    const { history } = renderApp(`${BASE}/devices?id=a52660817`, { basepath: BASE });
    const user = userEvent.setup();

    await user.type(await screen.findByLabelText("Username"), "mei.lin");
    await user.type(screen.getByLabelText("Password"), DEMO_ACCOUNT.password);
    await user.click(screen.getByRole("button", { name: "Sign in" }));

    // The shared link carried an open drawer; it is still open after signing in.
    expect(await screen.findByRole("dialog", { name: "Alex's desk" })).toBeInTheDocument();
    expect(history.location.pathname).toBe(`${BASE}/devices`);
    expect(new URLSearchParams(history.location.search).get("id")).toBe("a52660817");
  });
});
