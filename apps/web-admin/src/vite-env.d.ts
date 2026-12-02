/// <reference types="vite/client" />

interface ImportMetaEnv {
  /** Set to "0" in dev to talk to a real server instead of the in-browser mock. */
  readonly VITE_API_MOCK?: string;
  /** Where the dev server proxies `/api` and `/.well-known` when the mock is off. */
  readonly VITE_API_TARGET?: string;
}
