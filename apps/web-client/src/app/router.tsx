import {
  createRootRouteWithContext,
  createRoute,
  createRouter,
  Outlet,
  type RouterHistory,
  redirect,
  stringifySearchWith,
} from "@tanstack/react-router";
import { ROUTER_BASEPATH } from "../config";
import { ConnectPage } from "../pages/connect";
import { CrashPage, NotFoundPage } from "../pages/fallback";
import { SessionPage } from "../pages/session";
import type { ConnectionManager } from "./connection";

interface RouterContext {
  connection: ConnectionManager;
}

const rootRoute = createRootRouteWithContext<RouterContext>()({
  component: Outlet,
  notFoundComponent: NotFoundPage,
  errorComponent: CrashPage,
});

/** A device ID passed in the address (a shared link or the "try again" button). */
const peerParam = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

function parseSearch(search: string) {
  const params = new URLSearchParams(search);
  const [guest, duplicate] = params.getAll("guest");
  // An opaque code can be entirely numeric. Preserve the raw text without JSON coercion.
  return { ...Object.fromEntries(params), guest: duplicate === undefined ? guest : "" };
}

const connectRoute = createRoute({
  getParentRoute: () => rootRoute,
  path: "/",
  validateSearch: (
    search: Record<string, unknown>,
  ): { peer?: string | undefined; guest?: string | undefined } => ({
    peer: peerParam(search.peer),
    guest: typeof search.guest === "string" ? search.guest : undefined,
  }),
  // Going back to the connect page in the middle of a session returns to the session.
  beforeLoad: ({ context }) => {
    const { phase } = context.connection.getSnapshot();
    if (phase === "connecting" || phase === "live") throw redirect({ to: "/session" });
  },
  component: ConnectPage,
});

const sessionRoute = createRoute({
  getParentRoute: () => rootRoute,
  path: "/session",
  // A reload or a pasted link has no connection to show.
  beforeLoad: ({ context }) => {
    if (context.connection.getSnapshot().phase === "idle") throw redirect({ to: "/" });
  },
  component: SessionPage,
});

const routeTree = rootRoute.addChildren([connectRoute, sessionRoute]);

export function createAppRouter(
  context: RouterContext,
  options: { history?: RouterHistory; basepath?: string } = {},
) {
  return createRouter({
    routeTree,
    context,
    parseSearch,
    stringifySearch: stringifySearchWith(JSON.stringify),
    basepath: options.basepath ?? ROUTER_BASEPATH,
    ...(options.history ? { history: options.history } : {}),
    defaultPreload: "intent",
  });
}

declare module "@tanstack/react-router" {
  interface Register {
    router: ReturnType<typeof createAppRouter>;
  }
}
