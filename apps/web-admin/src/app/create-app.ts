import { ApiError, createClient, isApiError } from "@kubedesk/api-client";
import { MutationCache, QueryCache, QueryClient } from "@tanstack/react-query";
import { API_BASE_URL } from "../config";
import { type AccessApi, createAccessApi } from "./access-api";
import { AuthStore, persistentTokenStore } from "./auth";
import { createQrApi, type QrApi } from "./qr-api";

export interface AppServices {
  api: ReturnType<typeof createClient> & {
    policies: ReturnType<typeof createClient>["policies"] & {
      deleteGroup(groupId: string): Promise<void>;
    };
    qr: QrApi;
    access: AccessApi;
  };
  auth: AuthStore;
  queryClient: QueryClient;
}

export interface AppOptions {
  storage?: Storage | null;
  baseUrl?: string;
  fetch?: typeof fetch;
  loginLink?: string | null;
}

/** Wires the API client, the auth store and the query cache together. */
export function createApp(options: AppOptions = {}): AppServices {
  const tokens = persistentTokenStore(
    options.storage === undefined ? safeLocalStorage() : options.storage,
  );
  const baseUrl = options.baseUrl ?? API_BASE_URL;
  const rawFetch: typeof fetch = (input, init) => (options.fetch ?? globalThis.fetch)(input, init);
  // A session from a scan has no refresh token. When its access token is refused, answer the
  // client's refresh attempt locally instead of sending an empty token to the server.
  const sessionFetch: typeof fetch = (input, init) => {
    if (tokens.get()?.refresh_token === "" && String(input).endsWith("/auth/refresh")) {
      return Promise.resolve(
        Response.json(
          { error: { code: "unauthenticated", message: "This session cannot be renewed" } },
          { status: 401 },
        ),
      );
    }
    return rawFetch(input, init);
  };
  let auth: AuthStore;
  const api = createClient({
    baseUrl,
    fetch: sessionFetch,
    tokens,
    onAuthLost: () => auth.handleAuthLost(),
  });
  const qr = createQrApi({ baseUrl, fetch: rawFetch });
  const access = createAccessApi({ baseUrl, fetch: rawFetch, tokens, refresh: api.auth.refresh });
  auth = new AuthStore(api, tokens, qr, access);
  if (options.loginLink != null) auth.redeemLoginLink(options.loginLink);

  const connectedApi = {
    ...api,
    qr,
    access,
    policies: {
      ...api.policies,
      // This endpoint is supplied here until it is available in the shared client.
      async deleteGroup(groupId: string): Promise<void> {
        const base = baseUrl.replace(/\/+$/, "");
        const send = async () => {
          try {
            return await rawFetch(`${base}/policies/groups/${encodeURIComponent(groupId)}`, {
              method: "DELETE",
              headers: { Authorization: `Bearer ${tokens.get()?.access_token ?? ""}` },
            });
          } catch (cause) {
            throw new ApiError(
              "network_error",
              cause instanceof Error ? cause.message : "Network request failed",
              0,
            );
          }
        };
        const usedToken = tokens.get()?.access_token;
        let response = await send();
        if (response.status === 401 && tokens.get()) {
          if (tokens.get()?.access_token === usedToken) await api.auth.refresh();
          response = await send();
        }
        if (!response.ok) {
          const body = (await response.json().catch(() => null)) as {
            error?: { code?: string; message?: string };
          } | null;
          throw new ApiError(
            body?.error?.code ?? `http_${response.status}`,
            body?.error?.message ?? response.statusText,
            response.status,
          );
        }
      },
    },
  };

  // A 404 may mean the server stopped accepting this session; the store checks which it is.
  const onError = (error: unknown) => {
    if (isApiError(error) && error.status === 404) void auth.checkSessionAfterNotFound();
  };
  const queryClient = new QueryClient({
    queryCache: new QueryCache({ onError }),
    mutationCache: new MutationCache({ onError }),
    defaultOptions: {
      queries: {
        staleTime: 15_000,
        refetchOnWindowFocus: false,
        retry: (failureCount, error) =>
          failureCount < 2 && !(isApiError(error) && error.status >= 400 && error.status < 500),
      },
    },
  });
  return { api: connectedApi, auth, queryClient };
}

function safeLocalStorage(): Storage | null {
  try {
    return window.localStorage;
  } catch {
    return null;
  }
}
