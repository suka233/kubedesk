import { setupWorker } from "msw/browser";
import { TOKEN_KEY } from "../app/auth";
import { db } from "./db";
import { handlers, issueScanSession, issueTokens } from "./handlers";

/**
 * Starts the in-browser API mock. Query flags for development:
 * - `?mock=needs-admin` simulates a server with no users yet.
 * - `?mock=signed-in` starts already signed in as the first seeded admin.
 * - `?mock=qr` simulates a visit from outside the allowed networks: sign in by scanning.
 * - `?mock=scan-signed-in` starts inside a session from a scan; add `&ttl=<seconds>` to shorten it.
 * - `?mock=captcha` starts after three failed sign-ins, so the next attempt must answer an image.
 * - `?mock=locked` starts inside a cooldown; add `&wait=<seconds>` to change its length (45).
 * - `?mock=signed-in-plain` starts signed in as an administrator without two-step verification.
 */
export async function startMock() {
  const flag = new URLSearchParams(window.location.search).get("mock");
  if (flag === "needs-admin") db.needsAdmin = true;
  if (flag === "signed-in") {
    const admin = db.users.find((user) => user.role === "admin");
    if (admin) localStorage.setItem(TOKEN_KEY, JSON.stringify(issueTokens(admin)));
  }
  if (flag === "signed-in-plain") {
    const admin = db.users.find((user) => user.role === "admin" && !user.totp_enabled);
    if (admin) localStorage.setItem(TOKEN_KEY, JSON.stringify(issueTokens(admin)));
  }
  if (flag === "captcha") db.loginProtection.failures = 3;
  if (flag === "locked") {
    const wait = Number(new URLSearchParams(window.location.search).get("wait")) || 45;
    db.loginProtection.failures = 5;
    db.loginProtection.lockedUntil = Date.now() + wait * 1000;
  }
  if (flag === "qr" || flag === "scan-signed-in") db.adminLoginMode = "qr";
  if (flag === "scan-signed-in") {
    const admin = db.users.find((user) => user.role === "admin");
    const ttl = Number(new URLSearchParams(window.location.search).get("ttl"));
    if (ttl > 0) db.scanTtlSeconds = ttl;
    if (admin) {
      const { access_token, expires_in, expires_at } = issueScanSession(admin);
      localStorage.setItem(
        TOKEN_KEY,
        JSON.stringify({
          access_token,
          refresh_token: "",
          expires_in,
          scan_expires_at: expires_at,
        }),
      );
    }
  }
  await setupWorker(...handlers).start({
    serviceWorker: { url: `${import.meta.env.BASE_URL}mockServiceWorker.js` },
    onUnhandledFrame: "bypass",
    quiet: true,
  });
}
