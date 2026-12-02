import { createClient, isApiError } from "@kubedesk/api-client";
import { KubeDeskWeb } from "@kubedesk/web-sdk";
import { QueryClient } from "@tanstack/react-query";
import { API_BASE_URL } from "../config";
import { AccountStore, persistentTokenStore } from "./account";
import { type ClientApi, ConnectionManager, type CreateClient } from "./connection";

export interface AppServices {
  api: ReturnType<typeof createClient>;
  account: AccountStore;
  queryClient: QueryClient;
  connection: ConnectionManager;
}

export interface AppOptions {
  /** Where the account's tokens live; defaults to this tab's session storage. */
  storage?: Storage | null;
  /** Where recently used device IDs live; defaults to local storage. */
  recentStorage?: Storage | null;
  baseUrl?: string;
  fetch?: typeof fetch;
  server?: string;
  createClient?: CreateClient;
}

const defaultCreateClient: CreateClient = (options) =>
  KubeDeskWeb.create(options) as Promise<ClientApi>;

/** Wires the API client, the account store, the query cache and the connection manager. */
export function createServices(options: AppOptions = {}): AppServices {
  const tokens = persistentTokenStore(
    options.storage === undefined ? safeStorage("sessionStorage") : options.storage,
  );
  let account: AccountStore;
  const api = createClient({
    baseUrl: options.baseUrl ?? API_BASE_URL,
    ...(options.fetch ? { fetch: options.fetch } : {}),
    tokens,
    onAuthLost: () => account.handleAuthLost(),
  });
  account = new AccountStore(api, tokens);
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: {
        staleTime: 15_000,
        refetchOnWindowFocus: false,
        retry: (failureCount, error) =>
          failureCount < 2 && !(isApiError(error) && error.status >= 400 && error.status < 500),
      },
    },
  });
  const connection = new ConnectionManager({
    server: options.server ?? window.location.origin,
    createClient: options.createClient ?? defaultCreateClient,
    storage:
      options.recentStorage === undefined ? safeStorage("localStorage") : options.recentStorage,
  });
  return { api, account, queryClient, connection };
}

function safeStorage(name: "localStorage" | "sessionStorage"): Storage | null {
  try {
    return window[name];
  } catch {
    return null;
  }
}
