import { createMemoryHistory } from "@tanstack/react-router";
import { render } from "@testing-library/react";
import { vi } from "vitest";
import { App } from "../app/app";
import type { CreateClient } from "../app/connection";
import { createServices } from "../app/services";
import { fakeCreateClient } from "./fakes";

export interface BrowserFeatures {
  secureContext?: boolean;
  webCodecs?: boolean;
  indexedDb?: boolean;
}

export interface RenderOptions {
  browser?: BrowserFeatures;
  createClient?: CreateClient;
  fetch?: typeof fetch;
  locale?: "en" | "zh";
}

/** Gives jsdom the browser features the connect page checks for, so tests start from "capable". */
export function stubBrowser(features: BrowserFeatures = {}): void {
  vi.stubGlobal("VideoDecoder", features.webCodecs === false ? undefined : class {});
  vi.stubGlobal("indexedDB", features.indexedDb === false ? undefined : {});
  Object.defineProperty(window, "isSecureContext", {
    value: features.secureContext !== false,
    configurable: true,
  });
}

/** Mounts the whole app at `path`. */
export function renderApp(path = "/", options: RenderOptions = {}) {
  stubBrowser(options.browser);
  const services = createServices({
    storage: sessionStorage,
    recentStorage: localStorage,
    baseUrl: "http://localhost:3000/api/v1",
    server: "http://localhost:3000",
    createClient: options.createClient ?? fakeCreateClient().create,
    ...(options.fetch ? { fetch: options.fetch } : {}),
  });
  services.queryClient.setDefaultOptions({
    queries: { ...services.queryClient.getDefaultOptions().queries, retry: false },
  });
  const history = createMemoryHistory({ initialEntries: [path] });
  const result = render(
    <App services={services} locale={options.locale ?? "en"} router={{ history, basepath: "/" }} />,
  );
  return { ...result, services, history };
}
