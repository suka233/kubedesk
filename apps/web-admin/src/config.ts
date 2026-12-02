/** Product-level constants. Rebrand the console by changing the values here. */

/** Shown in the sidebar, the sign-in page and the document title. */
export const BRAND_NAME = "KubeDesk";

/** Executable used in the first-run instructions. */
export const SERVER_BINARY = "kubedesk-server";

/** Header carrying the HMAC of every webhook delivery. */
export const WEBHOOK_SIGNATURE_HEADER = "X-KubeDesk-Signature";

/** Environment variable that seeds the first administrator. */
export const BOOTSTRAP_ADMIN_ENV = "KD_BOOTSTRAP_ADMIN";

/** Where the web client is served, next to this console. It accepts a device ID as `?id=`. */
export const WEB_CLIENT_PATH = "/web/";

/** API base; the server hosts the console and the API on the same origin. */
export const API_BASE_URL = "/api/v1";

/** Router base path, derived from Vite's `base` (`/admin/` in production builds). */
export const ROUTER_BASEPATH = import.meta.env.BASE_URL.replace(/\/+$/, "") || "/";

/** How often the sign-in page asks whether the phone has approved the code. */
export const QR_POLL_INTERVAL_MS = 2000;

/** A session from a scan shows an end-of-session warning once this many seconds remain. */
export const SCAN_SESSION_WARNING_SECONDS = 120;
