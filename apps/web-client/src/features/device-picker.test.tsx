import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test, vi } from "vitest";
import { renderApp } from "../test/render";

const USER = {
  id: "u1",
  username: "mei",
  display_name: "Mei",
  role: "user",
  disabled: false,
  totp_enabled: false,
  created_at: "2026-01-01T00:00:00Z",
  last_login_at: null,
};

const device = (id: string, name: string, online: boolean, extra: object = {}) => ({
  id,
  name,
  alias: null,
  platform: "windows",
  os_version: "",
  app_version: "",
  fingerprint: "",
  online,
  last_seen_at: null,
  owner: null,
  group_id: null,
  tags: [],
  created_at: "2026-01-01T00:00:00Z",
  ...extra,
});

interface ApiOptions {
  login?: (body: Record<string, string>) => Response;
  failDevices?: boolean;
  failBooks?: boolean;
}

/** A tiny in-memory stand-in for the account API. */
function fakeApi(options: ApiOptions = {}) {
  const calls: string[] = [];
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
  const fetcher = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input));
    const path = url.pathname.replace("/api/v1", "");
    calls.push(`${init?.method ?? "GET"} ${path}`);
    if (path === "/auth/login") {
      const body = JSON.parse(String(init?.body)) as Record<string, string>;
      if (options.login) return options.login(body);
      return body.password === "right"
        ? json({ access_token: "a", refresh_token: "r", expires_in: 900, user: USER })
        : json({ error: { code: "invalid_credentials", message: "no" } }, 401);
    }
    if (path === "/auth/logout") return new Response(null, { status: 204 });
    if (path === "/devices") {
      if (options.failDevices) return json({ error: { code: "x", message: "boom" } }, 500);
      return json({
        items: [
          device("a0000001", "Office PC", true),
          device("a0000002", "Studio Mac", false, { platform: "macos", alias: "Studio" }),
          device("a0000003", "Laptop", true, { tags: ["travel"] }),
        ],
        next_cursor: null,
      });
    }
    if (path.startsWith("/address-books") && options.failBooks) {
      return json({ error: { code: "x", message: "boom" } }, 500);
    }
    if (path === "/address-books") {
      return json({ items: [{ id: "b1", name: "Work", shared_with: [] }], next_cursor: null });
    }
    if (path === "/address-books/b1/entries") {
      return json({
        items: [
          {
            id: "e1",
            device_id: "a0000001",
            alias: "Front desk",
            tags: ["office"],
            note: "",
            password_hint: null,
          },
        ],
        next_cursor: null,
      });
    }
    return json({ error: { code: "not_found", message: path } }, 404);
  });
  return { fetcher: fetcher as unknown as typeof fetch, calls };
}

async function signIn(user: ReturnType<typeof userEvent.setup>, password = "right") {
  await user.click(await screen.findByRole("button", { name: "Sign in to choose a device" }));
  await user.type(screen.getByLabelText("Username"), "mei");
  await user.type(screen.getByLabelText("Account password"), password);
  await user.click(screen.getByRole("button", { name: "Sign in" }));
}

describe("device picker", () => {
  test("is optional: signed out, the form still works and an invitation is shown", async () => {
    renderApp("/", { fetch: fakeApi().fetcher });
    expect(await screen.findByText(/Sign in to your KubeDesk account/)).toBeVisible();
    expect(screen.getByLabelText("Device ID")).toBeEnabled();
  });

  test("lists the address book first, then other devices, with presence", async () => {
    renderApp("/", { fetch: fakeApi().fetcher });
    await signIn(userEvent.setup());

    const book = await screen.findByRole("heading", { name: "Address book" });
    const rows = within(book.parentElement as HTMLElement).getAllByRole("button");
    expect(rows).toHaveLength(1);
    expect(rows[0]).toHaveTextContent("Front desk");
    expect(rows[0]).toHaveTextContent("a0000001");
    expect(rows[0]).toHaveTextContent("Online");

    const others = screen.getByRole("heading", { name: "Other devices" });
    const names = within(others.parentElement as HTMLElement)
      .getAllByRole("button")
      .map((button) => button.textContent);
    // Online devices sort before offline ones.
    expect(names[0]).toContain("Laptop");
    expect(names[1]).toContain("Studio");
    expect(names[1]).toContain("Offline");
  });

  test("choosing a device fills the form and moves to the password", async () => {
    renderApp("/", { fetch: fakeApi().fetcher });
    const user = userEvent.setup();
    await signIn(user);
    await user.click(await screen.findByRole("button", { name: /Studio/ }));
    expect(screen.getByLabelText("Device ID")).toHaveValue("a0000002");
    expect(screen.getByLabelText("Password")).toHaveFocus();
  });

  test("search narrows the list", async () => {
    renderApp("/", { fetch: fakeApi().fetcher });
    const user = userEvent.setup();
    await signIn(user);
    await user.type(await screen.findByRole("searchbox", { name: "Search devices" }), "travel");
    expect(screen.getByRole("button", { name: /Laptop/ })).toBeVisible();
    expect(screen.queryByRole("button", { name: /Studio/ })).not.toBeInTheDocument();

    await user.clear(screen.getByRole("searchbox", { name: "Search devices" }));
    await user.type(screen.getByRole("searchbox", { name: "Search devices" }), "zzz");
    expect(await screen.findByText(/No device matches/)).toBeVisible();
  });

  test("a wrong account password is reported and nothing is stored", async () => {
    renderApp("/", { fetch: fakeApi().fetcher });
    await signIn(userEvent.setup(), "wrong");
    expect(await screen.findByRole("alert")).toHaveTextContent("Incorrect username or password");
    expect(sessionStorage.getItem("kd.web.tokens")).toBeNull();
  });

  test("asks for a verification code when the account needs one", async () => {
    let attempts = 0;
    const api = fakeApi({
      login: (body) => {
        attempts++;
        if (!body.totp) {
          return new Response(
            JSON.stringify({ error: { code: "totp_required", message: "code" } }),
            {
              status: 401,
              headers: { "Content-Type": "application/json" },
            },
          );
        }
        return new Response(
          JSON.stringify({ access_token: "a", refresh_token: "r", expires_in: 900, user: USER }),
          { status: 200, headers: { "Content-Type": "application/json" } },
        );
      },
    });
    renderApp("/", { fetch: api.fetcher });
    const user = userEvent.setup();
    await signIn(user);
    await user.type(await screen.findByLabelText("Verification code"), "123456");
    expect(await screen.findByRole("heading", { name: "Address book" })).toBeVisible();
    expect(attempts).toBe(2);
  });

  test("one source failing still shows the other; both failing offers a retry", async () => {
    renderApp("/", { fetch: fakeApi({ failDevices: true }).fetcher });
    await signIn(userEvent.setup());
    expect(await screen.findByRole("heading", { name: "Address book" })).toBeVisible();
    expect(screen.getByRole("button", { name: /Front desk/ })).toBeVisible();
  });

  test("a list that cannot load at all shows a retry instead of an empty page", async () => {
    renderApp("/", { fetch: fakeApi({ failDevices: true, failBooks: true }).fetcher });
    await signIn(userEvent.setup());
    expect(await screen.findByText("Couldn't load your devices.")).toBeVisible();
    expect(screen.getByRole("button", { name: "Try again" })).toBeVisible();
  });

  test("signing out returns to the invitation", async () => {
    const api = fakeApi();
    renderApp("/", { fetch: api.fetcher });
    const user = userEvent.setup();
    await signIn(user);
    await screen.findByRole("heading", { name: "Address book" });
    await user.click(screen.getByRole("button", { name: "Sign out" }));
    await waitFor(() => expect(screen.getByText(/Sign in to your KubeDesk account/)).toBeVisible());
    expect(api.calls).toContain("POST /auth/logout");
  });
});
