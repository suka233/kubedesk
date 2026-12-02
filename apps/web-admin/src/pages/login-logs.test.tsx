import { screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { delay, HttpResponse, http } from "msw";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { db } from "../mocks/db";
import { server } from "../mocks/node";
import { renderApp } from "../test/render";

const TABLE = { name: "Sign-in log" };

/** The body rows of the table, as text. */
function rows(): HTMLElement[] {
  return within(screen.getByRole("table", TABLE)).getAllByRole("row").slice(1);
}

async function openLog(search = "") {
  const view = renderApp(`/login-logs${search}`, { signedInAs: "admin" });
  await screen.findByRole("table", TABLE);
  await waitFor(() => expect(rows().length).toBeGreaterThan(1));
  return { ...view, user: userEvent.setup() };
}

describe("sign-in log", () => {
  test("lists attempts newest first, each result in words", async () => {
    await openLog();

    const first = rows()[0] as HTMLElement;
    expect(within(first).getByText("admin")).toBeInTheDocument();
    expect(within(first).getByText("Success")).toBeInTheDocument();

    const text = screen.getByRole("table", TABLE).textContent ?? "";
    for (const label of [
      "Success",
      "Failed",
      "Image required",
      "Cooldown",
      "Scan approved",
      "Scan declined",
      "Two-step failed",
    ]) {
      expect(text).toContain(label);
    }
    // Reasons are explained, not shown as codes.
    expect(text).toContain("Wrong account or password");
    expect(text).not.toContain("invalid_credentials");
  });

  test("names the browser behind each attempt", async () => {
    await openLog();
    expect(screen.getAllByText("Chrome · macOS").length).toBeGreaterThan(0);
    expect(screen.getAllByText("KubeDesk 0.1 (macOS)").length).toBeGreaterThan(0);
  });

  test("filters by result and remembers it in the address", async () => {
    const { user, history } = await openLog();

    await user.selectOptions(screen.getByRole("combobox", { name: "Result" }), "login_locked");

    await waitFor(() => {
      const shown = rows();
      expect(shown).toHaveLength(db.loginLogs.filter((e) => e.result === "login_locked").length);
      for (const row of shown) expect(within(row).getByText("Cooldown")).toBeInTheDocument();
    });
    expect(history.location.search).toContain("result=login_locked");
  });

  test("filters by account and by address", async () => {
    const { user } = await openLog();

    await user.type(screen.getByRole("searchbox", { name: "Account" }), "reception");
    await waitFor(() => expect(rows()).toHaveLength(2));
    for (const row of rows()) expect(within(row).getByText("reception")).toBeInTheDocument();

    await user.click(screen.getByRole("button", { name: "Clear filters" }));
    await waitFor(() => expect(rows().length).toBeGreaterThan(2));

    await user.type(screen.getByRole("searchbox", { name: "IP address" }), "203.0.113.77");
    await waitFor(() => {
      const away = db.loginLogs.filter((e) => e.ip === "203.0.113.77").length;
      expect(rows()).toHaveLength(Math.min(away, 25));
    });
    expect(screen.queryByText("198.51.100.23")).not.toBeInTheDocument();
  });

  test("filters by day", async () => {
    const { user } = await openLog();
    const old = new Date(Date.now() - 4200 * 60_000);
    const day = `${old.getFullYear()}-${String(old.getMonth() + 1).padStart(2, "0")}-${String(old.getDate()).padStart(2, "0")}`;

    await user.type(screen.getByLabelText("From"), day);

    await waitFor(() => expect(screen.getByRole("table", TABLE)).toBeInTheDocument());
    // Everything is still newer than that morning, so nothing disappears.
    await waitFor(() => expect(rows().length).toBeGreaterThan(1));

    const tomorrow = new Date(Date.now() + 86_400_000);
    const next = `${tomorrow.getFullYear()}-${String(tomorrow.getMonth() + 1).padStart(2, "0")}-${String(tomorrow.getDate()).padStart(2, "0")}`;
    await user.clear(screen.getByLabelText("From"));
    await user.type(screen.getByLabelText("From"), next);
    expect(await screen.findByText("No entries match")).toBeInTheDocument();
  });

  test("says so when a filter matches nothing, and clears it", async () => {
    const { user } = await openLog();
    await user.type(screen.getByRole("searchbox", { name: "Account" }), "no-such-person");

    expect(await screen.findByText("No entries match")).toBeInTheDocument();
    await user.click(screen.getAllByRole("button", { name: "Clear filters" })[0] as HTMLElement);
    await waitFor(() => expect(rows().length).toBeGreaterThan(2));
  });

  test("pages forwards and back", async () => {
    const { user } = await openLog();
    const firstPage = rows().map((row) => row.textContent);
    expect(rows()).toHaveLength(25);
    expect(screen.getByText(/Page 1/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Previous" })).toBeDisabled();

    await user.click(screen.getByRole("button", { name: "Next" }));
    await screen.findByText(/Page 2/);
    await waitFor(() => expect(rows()).toHaveLength(db.loginLogs.length - 25));
    expect(rows().map((row) => row.textContent)).not.toEqual(firstPage);
    expect(screen.getByRole("button", { name: "Next" })).toBeDisabled();

    await user.click(screen.getByRole("button", { name: "Previous" }));
    await screen.findByText(/Page 1/);
    await waitFor(() => expect(rows().map((row) => row.textContent)).toEqual(firstPage));
  });

  test("opens the full details of an entry", async () => {
    const { user } = await openLog();
    const target = db.loginLogs[0];
    await user.click(within(rows()[0] as HTMLElement).getByRole("button"));

    const dialog = await screen.findByRole("dialog");
    expect(within(dialog).getByText(target?.user_agent ?? "")).toBeInTheDocument();
    expect(within(dialog).getByText(target?.id ?? "")).toBeInTheDocument();
  });

  test("shows an error with a way to retry", async () => {
    server.use(
      http.get("/api/v1/login-logs", () => new HttpResponse(null, { status: 500 }), { once: true }),
    );
    renderApp("/login-logs", { signedInAs: "admin" });
    expect(await screen.findByRole("alert")).toHaveTextContent("Something went wrong");
    await userEvent.setup().click(screen.getByRole("button", { name: "Try again" }));
    await waitFor(() => expect(rows().length).toBeGreaterThan(1));
  });
});

const BOM = "\uFEFF";

/** The bytes of the file the page offered for download. */
async function downloadedBytes(): Promise<Uint8Array> {
  const blob = vi.mocked(URL.createObjectURL).mock.calls[0]?.[0] as Blob;
  return new Uint8Array(await blob.arrayBuffer());
}

/** How many UTF-8 byte order marks the file opens with. */
function leadingBoms(bytes: Uint8Array): number {
  let count = 0;
  while (
    bytes[count * 3] === 0xef &&
    bytes[count * 3 + 1] === 0xbb &&
    bytes[count * 3 + 2] === 0xbf
  ) {
    count += 1;
  }
  return count;
}

describe("export", () => {
  beforeEach(() => {
    URL.createObjectURL = vi.fn(() => "blob:log");
    URL.revokeObjectURL = vi.fn();
    vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => undefined);
  });
  afterEach(() => {
    vi.restoreAllMocks();
  });

  test("downloads exactly what the filters show", async () => {
    const seen: string[] = [];
    server.use(
      http.get("/api/v1/login-logs/export", ({ request }) => {
        seen.push(new URL(request.url).search);
        return new HttpResponse("id,at\n", { headers: { "Content-Type": "text/csv" } });
      }),
    );
    const { user } = await openLog("?result=failure");
    await waitFor(() => expect(rows().length).toBeGreaterThan(0));

    await user.click(screen.getByRole("button", { name: "Export CSV" }));

    expect(await screen.findByText("Sign-in log exported.")).toBeInTheDocument();
    expect(seen).toHaveLength(1);
    const query = new URLSearchParams(seen[0]);
    expect(query.get("result")).toBe("failure");
    expect(query.get("format")).toBe("csv");
    expect(query.has("limit")).toBe(false);
    expect(URL.createObjectURL).toHaveBeenCalledTimes(1);
  });

  test("hands over the file as the server sent it, with a single BOM", async () => {
    server.use(
      http.get("/api/v1/login-logs/export", () => {
        return new HttpResponse(`${BOM}id,at\n`, { headers: { "Content-Type": "text/csv" } });
      }),
    );
    const { user } = await openLog();
    await user.click(screen.getByRole("button", { name: "Export CSV" }));
    await screen.findByText("Sign-in log exported.");

    const bytes = await downloadedBytes();
    expect(leadingBoms(bytes)).toBe(1);
    expect(new TextDecoder().decode(bytes.slice(3))).toBe("id,at\n");
  });

  test("the preview server's file carries one BOM too", async () => {
    const { user } = await openLog();
    await user.click(screen.getByRole("button", { name: "Export CSV" }));
    await screen.findByText("Sign-in log exported.");

    const bytes = await downloadedBytes();
    expect(leadingBoms(bytes)).toBe(1);
    expect(new TextDecoder().decode(bytes.slice(3))).toMatch(/^id,at,username,ip,/);
  });

  test("tells the admin when the export fails", async () => {
    server.use(
      http.get("/api/v1/login-logs/export", async () => {
        await delay(0);
        return new HttpResponse(null, { status: 500 });
      }),
    );
    const { user } = await openLog();
    await user.click(screen.getByRole("button", { name: "Export CSV" }));
    expect(await screen.findByText(/The server hit an error/)).toBeInTheDocument();
  });
});

describe("releasing a cooldown", () => {
  test("releases an account by name", async () => {
    db.loginProtection.failures = 5;
    db.loginProtection.lockedUntil = Date.now() + 60_000;
    const sent: unknown[] = [];
    server.use(
      http.post("/api/v1/auth/login/unlock", async ({ request }) => {
        sent.push(await request.clone().json());
        return new HttpResponse(null, { status: 204 });
      }),
    );
    const { user } = await openLog();

    await user.click(screen.getByRole("button", { name: "Release cooldown" }));
    const dialog = await screen.findByRole("dialog", { name: "Release a cooldown" });
    await user.type(within(dialog).getByLabelText("Account name"), "admin");
    await user.click(within(dialog).getByRole("button", { name: "Release" }));

    expect(await screen.findByText("Cooldown released for admin.")).toBeInTheDocument();
    expect(sent).toEqual([{ username: "admin" }]);
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
  });

  test("releases an address", async () => {
    const sent: unknown[] = [];
    server.use(
      http.post("/api/v1/auth/login/unlock", async ({ request }) => {
        sent.push(await request.clone().json());
        return new HttpResponse(null, { status: 204 });
      }),
    );
    const { user } = await openLog();

    await user.click(screen.getByRole("button", { name: "Release cooldown" }));
    const dialog = await screen.findByRole("dialog");
    await user.click(within(dialog).getByRole("radio", { name: "IP address" }));
    await user.type(within(dialog).getByRole("textbox", { name: "IP address" }), "203.0.113.77");
    await user.click(within(dialog).getByRole("button", { name: "Release" }));

    expect(await screen.findByText("Cooldown released for 203.0.113.77.")).toBeInTheDocument();
    expect(sent).toEqual([{ ip: "203.0.113.77" }]);
  });

  test("a cooldown row has a shortcut that fills in the account", async () => {
    const { user } = await openLog();
    const locked = rows().find((row) => within(row).queryByText("Cooldown"));
    expect(locked).toBeDefined();

    await user.click(
      within(locked as HTMLElement).getByRole("button", { name: /Release cooldown for/ }),
    );

    const dialog = await screen.findByRole("dialog", { name: "Release a cooldown" });
    expect(within(dialog).getByLabelText("Account name")).toHaveValue("admin");
  });

  test("explains when this network may not release cooldowns", async () => {
    renderApp("/login-logs", { signedInAs: "admin", scanSessionSeconds: 1800 });
    await screen.findByRole("table", TABLE);
    const user = userEvent.setup();

    await user.click(screen.getByRole("button", { name: "Release cooldown" }));
    const dialog = await screen.findByRole("dialog");
    await user.type(within(dialog).getByLabelText("Account name"), "admin");
    await user.click(within(dialog).getByRole("button", { name: "Release" }));

    expect(await within(dialog).findByRole("alert")).toHaveTextContent(
      "This network cannot release cooldowns",
    );
    // The dialog stays so the admin can read why; the session is still good.
    expect(screen.getByRole("dialog")).toBeInTheDocument();
  });

  test("lets a person who has been locked out sign in again at once", async () => {
    db.loginProtection.failures = 7;
    db.loginProtection.lockedUntil = Date.now() + 60_000;
    const { user } = await openLog();
    await user.click(screen.getByRole("button", { name: "Release cooldown" }));
    const dialog = await screen.findByRole("dialog");
    await user.type(within(dialog).getByLabelText("Account name"), "mei.lin");
    await user.click(within(dialog).getByRole("button", { name: "Release" }));
    await screen.findByText("Cooldown released for mei.lin.");

    expect(db.loginProtection.lockedUntil).toBeNull();
    expect(db.loginProtection.failures).toBe(0);
  });
});
