/** Product-level constants. */

/** Shown on the connect page and in the document title. */
export const BRAND_NAME = "KubeDesk";

/** API base; the server hosts this page and the API on the same origin. */
export const API_BASE_URL = "/api/v1";

/** Router base path, derived from Vite's `base` (`/web/` in production builds). */
export const ROUTER_BASEPATH = import.meta.env.BASE_URL.replace(/\/+$/, "") || "/";

/** Device IDs: an ASCII letter, then letters, digits, `_` or `-`; 2 to 32 characters in all. */
export const DEVICE_ID_PATTERN = /^[A-Za-z][A-Za-z0-9_-]{1,31}$/;

/** How many recently used devices the connect page remembers. */
export const RECENT_LIMIT = 6;
