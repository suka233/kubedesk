import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { delay, HttpResponse, http } from "msw";
import { describe, expect, test, vi } from "vitest";
import { TOKEN_KEY } from "../app/auth";
import { db } from "../mocks/db";
import { DEMO_ACCOUNT } from "../mocks/demo-account";
import { approvePendingQrLogins, rejectPendingQrLogins } from "../mocks/handlers";
import { server } from "../mocks/node";
import { renderApp } from "../test/render";

// Poll quickly so the flows below finish in a blink instead of every two seconds.
vi.mock("../config", async (importOriginal) => ({
  ...(await importOriginal<typeof import("../config")>()),
  QR_POLL_INTERVAL_MS: 25,
}));

const CODE = { name: "Sign-in QR code" };

/** The path of the drawn code, so two codes can be told apart. */
async function codeShape() {
  const image = await screen.findByRole("img", CODE);
  return image.querySelector("path")?.getAttribute("d");
}

describe("sign in on a network that requires scanning", () => {
  test("shows only a code, never a password field", async () => {
    db.adminLoginMode = "qr";
    renderApp("/login");

    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
    expect(screen.getByText(/Scan with the KubeDesk phone app/)).toBeInTheDocument();
    expect(screen.getByText(/Code expires in \d:\d\d/)).toBeInTheDocument();
    expect(screen.queryByLabelText("Password")).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Username")).not.toBeInTheDocument();
    expect(db.qrLogins.size).toBe(1);
  });

  test("keeps the password form on an allowed network", async () => {
    renderApp("/login");

    expect(await screen.findByLabelText("Password")).toBeInTheDocument();
    expect(screen.queryByRole("img", CODE)).not.toBeInTheDocument();
    expect(db.qrLogins.size).toBe(0);
  });

  test("falls back to the password form when the server cannot say", async () => {
    server.use(
      http.get("/api/v1/auth/admin-login-mode", () =>
        HttpResponse.json({ error: { code: "not_found", message: "Not Found" } }, { status: 404 }),
      ),
    );
    renderApp("/login");

    expect(await screen.findByLabelText("Password")).toBeInTheDocument();
  });

  test("reports a failure to learn the mode and lets the user retry", async () => {
    server.use(
      http.get("/api/v1/auth/admin-login-mode", () => new HttpResponse(null, { status: 500 }), {
        once: true,
      }),
    );
    renderApp("/login");

    expect(await screen.findByRole("alert")).toHaveTextContent("Something went wrong");
    db.adminLoginMode = "qr";
    await userEvent.setup().click(screen.getByRole("button", { name: "Try again" }));
    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
  });

  test("enters the console once a phone approves, with an access token only", async () => {
    db.adminLoginMode = "qr";
    const { history } = renderApp("/login?redirect=%2Fgroups");
    await screen.findByRole("img", CODE);

    approvePendingQrLogins();

    expect(await screen.findAllByRole("heading", { name: "Groups" })).not.toHaveLength(0);
    expect(history.location.pathname).toBe("/groups");
    const stored = JSON.parse(localStorage.getItem(TOKEN_KEY) ?? "{}");
    expect(stored.refresh_token).toBe("");
    expect(Date.parse(stored.scan_expires_at)).toBeGreaterThan(Date.now());
    // The sidebar says how long the session lasts.
    expect(screen.getByText(/Scan session · \d+:\d\d left/)).toBeInTheDocument();
  });

  test("swaps in a new code, with a note, when the code expires", async () => {
    db.adminLoginMode = "qr";
    db.qrTtlMs = 250;
    renderApp("/login");
    const first = await codeShape();

    expect(
      await screen.findByText("The previous code stopped working, so a new one is shown."),
    ).toBeInTheDocument();
    await waitFor(async () => expect(await codeShape()).not.toBe(first));
    expect(db.qrLogins.size).toBeGreaterThan(1);
  });

  test("swaps in a new code when the phone declines", async () => {
    db.adminLoginMode = "qr";
    renderApp("/login");
    const first = await codeShape();

    rejectPendingQrLogins();

    expect(await screen.findByText(/The previous code stopped working/)).toBeInTheDocument();
    await waitFor(async () => expect(await codeShape()).not.toBe(first));
  });

  test("offers a new code on request", async () => {
    db.adminLoginMode = "qr";
    renderApp("/login");
    const first = await codeShape();

    await userEvent.setup().click(screen.getByRole("button", { name: "Get a new code" }));

    await waitFor(async () => expect(await codeShape()).not.toBe(first));
  });

  test("says so, and keeps going, when the server cannot be reached", async () => {
    db.adminLoginMode = "qr";
    renderApp("/login");
    await screen.findByRole("img", CODE);

    server.use(http.get("/api/v1/auth/qr/:id", () => HttpResponse.error()));
    expect(await screen.findByText("Cannot reach the server. Trying again…")).toBeInTheDocument();
    expect(screen.getByRole("img", CODE)).toBeInTheDocument();

    server.resetHandlers();
    approvePendingQrLogins();
    expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();
  });

  test("explains a failure to start and lets the user try again", async () => {
    db.adminLoginMode = "qr";
    server.use(
      http.post(
        "/api/v1/auth/qr/start",
        () =>
          HttpResponse.json({ error: { code: "rate_limited", message: "slow" } }, { status: 429 }),
        { once: true },
      ),
    );
    renderApp("/login");

    expect(await screen.findByRole("alert")).toHaveTextContent("Too many attempts");
    await userEvent.setup().click(screen.getByRole("button", { name: "Try again" }));
    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
  });

  test("renders in Chinese", async () => {
    db.adminLoginMode = "qr";
    renderApp("/login", { locale: "zh" });

    expect(await screen.findByRole("img", { name: "登录二维码" })).toBeInTheDocument();
    expect(screen.getByText("用 KubeDesk 手机 App 扫码，并在手机上确认")).toBeInTheDocument();
  });
});

describe("a session that came from a scan", () => {
  test("ends at its deadline and returns to a fresh code", async () => {
    db.adminLoginMode = "qr";
    db.scanTtlSeconds = 1;
    renderApp("/login");
    await screen.findByRole("img", CODE);
    approvePendingQrLogins();
    expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();

    expect(
      await screen.findByText("Your admin session has ended. Scan a new code to continue."),
    ).toBeInTheDocument();
    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
    expect(localStorage.getItem(TOKEN_KEY)).toBeNull();
  });

  test("warns when two minutes are left, and not before", async () => {
    renderApp("/", { signedInAs: DEMO_ACCOUNT.username, scanSessionSeconds: 100 });
    expect(await screen.findByText(/Your admin session ends in 1:\d\d\./)).toBeInTheDocument();
    expect(screen.getByRole("alert")).toHaveTextContent("under 2 minutes");
  });

  test("stays quiet while there is plenty of time", async () => {
    renderApp("/", { signedInAs: DEMO_ACCOUNT.username, scanSessionSeconds: 600 });
    await screen.findByRole("heading", { name: "Overview" });

    expect(screen.queryByText(/Your admin session ends in/)).not.toBeInTheDocument();
    expect(screen.getByText(/Scan session · \d+:\d\d left/)).toBeInTheDocument();
  });

  test("lets the user scan again before the end", async () => {
    renderApp("/", { signedInAs: DEMO_ACCOUNT.username, scanSessionSeconds: 100 });
    await userEvent.setup().click(await screen.findByRole("button", { name: "Scan again now" }));

    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
    expect(localStorage.getItem(TOKEN_KEY)).toBeNull();
  });

  test("is cleared on load when its deadline has already passed", async () => {
    renderApp("/users", { signedInAs: DEMO_ACCOUNT.username, scanSessionSeconds: -5 });

    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
    expect(screen.getByText(/Your admin session has ended/)).toBeInTheDocument();
    expect(localStorage.getItem(TOKEN_KEY)).toBeNull();
  });

  test("ends when the server hides the management API, and returns to the code", async () => {
    const { history } = renderApp("/users", {
      signedInAs: DEMO_ACCOUNT.username,
      scanSessionSeconds: 600,
    });
    // Let the initial Users request finish so the settings request triggers the redirect.
    await screen.findByRole("table", { name: "Users", busy: false });
    // The server stops accepting the session, so management calls now answer 404.
    db.accessTokens.clear();

    await userEvent.setup().click(screen.getByRole("link", { name: "Server settings" }));

    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
    expect(screen.getByText(/Your admin session has ended/)).toBeInTheDocument();
    expect(new URLSearchParams(history.location.search).get("redirect")).toBe("/settings");
  });

  test("survives a 404 that only means something is missing", async () => {
    server.use(
      http.get("/api/v1/users", () =>
        HttpResponse.json(
          { error: { code: "not_found", message: "Resource not found" } },
          { status: 404 },
        ),
      ),
    );
    renderApp("/users", { signedInAs: DEMO_ACCOUNT.username, scanSessionSeconds: 600 });

    // The page reports the failure, and the session is still there.
    expect(await screen.findByRole("alert")).toBeInTheDocument();
    await delay(100);
    expect(screen.queryByRole("img", CODE)).not.toBeInTheDocument();
    expect(localStorage.getItem(TOKEN_KEY)).not.toBeNull();
  });

  test("is not refreshed when the server refuses its token", async () => {
    let refreshes = 0;
    server.use(
      http.post("/api/v1/auth/refresh", () => {
        refreshes += 1;
        return HttpResponse.json({ error: { code: "x", message: "x" } }, { status: 401 });
      }),
      http.get("/api/v1/devices", () =>
        HttpResponse.json(
          { error: { code: "unauthenticated", message: "expired" } },
          { status: 401 },
        ),
      ),
    );
    renderApp("/devices", { signedInAs: DEMO_ACCOUNT.username, scanSessionSeconds: 600 });

    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
    expect(refreshes).toBe(0);
    expect(screen.getByText(/Your admin session has ended/)).toBeInTheDocument();
  });
});

describe("a password session met on a network that requires scanning", () => {
  test("is dropped on load, with a pointer to the code", async () => {
    db.adminLoginMode = "qr";
    renderApp("/", { signedInAs: DEMO_ACCOUNT.username });

    expect(await screen.findByRole("img", CODE)).toBeInTheDocument();
    expect(screen.getByText(/needs a phone scan to open the console/)).toBeInTheDocument();
    expect(localStorage.getItem(TOKEN_KEY)).toBeNull();
  });
});
