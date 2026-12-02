import { createMemoryHistory } from "@tanstack/react-router";
import { render } from "@testing-library/react";
import { App } from "../app/app";
import { TOKEN_KEY } from "../app/auth";
import { createApp } from "../app/create-app";
import { db } from "../mocks/db";
import { issueScanSession, issueTokens } from "../mocks/handlers";

/** Same origin jsdom reports, so the mock handlers' relative paths resolve. */
const BASE_URL = "http://localhost:3000/api/v1";

export interface RenderOptions {
  /** Pre-seed a stored session for this seeded username. */
  signedInAs?: string;
  /** Start with an access token the server rejects, so the first request has to refresh. */
  expiredAccessToken?: boolean;
  /**
   * With `signedInAs`: start inside a session that came from scanning a code, ending after this
   * many seconds. Also makes the server require scanning, as it does outside the allowed networks.
   */
  scanSessionSeconds?: number;
  locale?: "en" | "zh";
  /** Router base path; the console is served under `/admin` in production. Defaults to `/`. */
  basepath?: string;
}

/** Mounts the whole app at `path` (including any base path) against the in-memory mock API. */
export function renderApp(path = "/", options: RenderOptions = {}) {
  if (options.signedInAs) {
    const user = db.users.find((u) => u.username === options.signedInAs);
    if (!user) throw new Error(`unknown seeded user ${options.signedInAs}`);
    if (options.scanSessionSeconds !== undefined) {
      db.adminLoginMode = "qr";
      db.scanTtlSeconds = options.scanSessionSeconds;
      const { access_token, expires_in, expires_at } = issueScanSession(user);
      const stored = { access_token, refresh_token: "", expires_in, scan_expires_at: expires_at };
      localStorage.setItem(TOKEN_KEY, JSON.stringify(stored));
    } else {
      const tokens = issueTokens(user);
      if (options.expiredAccessToken) tokens.access_token = "expired";
      localStorage.setItem(TOKEN_KEY, JSON.stringify(tokens));
    }
  }
  const services = createApp({ storage: localStorage, baseUrl: BASE_URL });
  // Failed queries should surface immediately instead of retrying with backoff.
  services.queryClient.setDefaultOptions({
    queries: { ...services.queryClient.getDefaultOptions().queries, retry: false },
  });
  const history = createMemoryHistory({ initialEntries: [path] });
  const router = { history, basepath: options.basepath ?? "/" };
  const result = render(
    <App services={services} locale={options.locale ?? "en"} router={router} />,
  );
  return { ...result, services, history };
}
