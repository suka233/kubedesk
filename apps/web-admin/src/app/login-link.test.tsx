import { createMemoryHistory } from "@tanstack/react-router";
import { render, screen } from "@testing-library/react";
import { HttpResponse, http } from "msw";
import { StrictMode } from "react";
import { afterEach, expect, test, vi } from "vitest";
import { db } from "../mocks/db";
import { issueTokens } from "../mocks/handlers";
import { server } from "../mocks/node";
import { App } from "./app";
import { TOKEN_KEY, takeLoginLink } from "./auth";
import { createApp } from "./create-app";

const BASE = "/admin";
const LINK = "test-token";

function openPage(path: string) {
  window.history.replaceState(null, "", path);
  const loginLink = takeLoginLink();
  const services = createApp({
    baseUrl: `${window.location.origin}/api/v1`,
    storage: localStorage,
    loginLink,
  });
  const history = createMemoryHistory({
    initialEntries: [`${window.location.pathname}${window.location.search}${window.location.hash}`],
  });
  const view = render(
    <StrictMode>
      <App services={services} locale="en" router={{ history, basepath: BASE }} />
    </StrictMode>,
  );
  return { ...view, history };
}

afterEach(() => {
  window.history.replaceState(null, "", "/");
});

test("removes the fragment before exchange and restores the signed-in session after reload", async () => {
  db.adminLoginMode = "qr";
  const admin = db.users.find(({ username }) => username === "admin");
  if (!admin) throw new Error("Missing mock administrator");
  const { password: _, ...account } = admin;
  const user = { ...account, admin_trusted: true, admin_login_link: true };
  const tokens = issueTokens(admin);
  const exchange = vi.fn(async (request: Request) => {
    expect(window.location.hash).toBe("");
    expect(window.location.search).toBe("?source=startup");
    expect(request.headers.has("Authorization")).toBe(false);
    expect(await request.json()).toEqual({ token: LINK });
    return HttpResponse.json({ ...tokens, user });
  });
  server.use(
    http.post("/api/v1/auth/login-link", ({ request }) => exchange(request)),
    http.get("/api/v1/auth/me", ({ request }) => {
      expect(request.headers.get("Authorization")).toBe(`Bearer ${tokens.access_token}`);
      return HttpResponse.json(user);
    }),
  );
  const first = openPage(`${BASE}/?source=startup#login=${LINK}`);
  expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();
  expect(first.history.location.pathname).toBe(`${BASE}/`);
  expect(first.history.location.hash).toBe("");
  expect(exchange).toHaveBeenCalledTimes(1);
  expect(JSON.parse(localStorage.getItem(TOKEN_KEY) ?? "null")).toEqual(tokens);
  first.unmount();

  openPage(`${BASE}/`);
  expect(await screen.findByRole("heading", { name: "Overview" })).toBeInTheDocument();
  expect(exchange).toHaveBeenCalledTimes(1);
});

test.each([
  ["login_link_expired", 410, "This sign-in link has expired.", "qr"],
  ["login_link_used", 410, "This sign-in link has already been used.", "password"],
  ["login_link_invalid", 401, "This sign-in link is invalid.", "password"],
] as const)("shows %s on the sign-in page", async (code, status, message, mode) => {
  db.adminLoginMode = mode;
  server.use(
    http.post("/api/v1/auth/login-link", () => {
      expect(window.location.hash).toBe("");
      return HttpResponse.json({ error: { code, message: "Server response" } }, { status });
    }),
  );
  const { history } = openPage(`${BASE}/#login=${LINK}`);
  expect(await screen.findByRole("alert")).toHaveTextContent(message);
  expect(history.location.pathname).toBe(`${BASE}/login`);
  expect(history.location.search).not.toContain(LINK);
  expect(localStorage.getItem(TOKEN_KEY)).toBeNull();
  if (mode === "qr")
    expect(await screen.findByRole("img", { name: "Sign-in QR code" })).toBeInTheDocument();
  else expect(await screen.findByLabelText("Password")).toBeInTheDocument();
});

test("keeps fragments that have no sign-in link", () => {
  window.history.replaceState({ keep: true }, "", `${BASE}/#details`);
  expect(takeLoginLink()).toBeNull();
  expect(window.location.hash).toBe("#details");
  expect(window.history.state).toEqual({ keep: true });
});
