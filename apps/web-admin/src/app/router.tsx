import {
  createRootRouteWithContext,
  createRoute,
  createRouter,
  Link,
  Outlet,
  type RouterHistory,
  redirect,
} from "@tanstack/react-router";
import { ROUTER_BASEPATH } from "../config";
import { useT } from "../i18n";
import { Shell } from "../layout/shell";
import { AddressBooksPage } from "../pages/address-books";
import { AgentTokensPage } from "../pages/agent-tokens";
import { AuditPage } from "../pages/audit";
import { DevicesPage } from "../pages/devices";
import { GroupsPage } from "../pages/groups";
import { LoginPage } from "../pages/login";
import { LoginLogsPage } from "../pages/login-logs";
import { OverviewPage } from "../pages/overview";
import { PoliciesPage } from "../pages/policies";
import { SecurityPage } from "../pages/security";
import { SessionsPage } from "../pages/sessions";
import { SettingsPage } from "../pages/settings";
import { UsersPage } from "../pages/users";
import { WebhooksPage } from "../pages/webhooks";
import { Button } from "../ui/button";
import { EmptyState } from "../ui/states";
import type { AuthStore } from "./auth";

interface RouterContext {
  auth: AuthStore;
}

/** Search params arrive JSON-decoded, so a numeric-looking ID can show up as a number. */
const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== ""
    ? value
    : typeof value === "number"
      ? String(value)
      : undefined;

function NotFound() {
  const t = useT();
  return (
    <div className="grid min-h-[60dvh] place-items-center p-6">
      <EmptyState
        title={t("error.notFoundPage.title")}
        description={t("error.notFoundPage.body")}
        action={
          <Link to="/">
            <Button variant="primary">{t("error.notFoundPage.cta")}</Button>
          </Link>
        }
      />
    </div>
  );
}

const rootRoute = createRootRouteWithContext<RouterContext>()({
  component: Outlet,
  notFoundComponent: NotFound,
});

const loginRoute = createRoute({
  getParentRoute: () => rootRoute,
  path: "/login",
  validateSearch: (search: Record<string, unknown>): { redirect?: string | undefined } => ({
    redirect: text(search.redirect),
  }),
  beforeLoad: async ({ context }) => {
    if (await context.auth.ensureUser()) throw redirect({ to: "/" });
  },
  component: LoginPage,
});

/**
 * Everything below requires a signed-in administrator; anonymous visitors are sent to sign in.
 * `id` is the device shown in the detail drawer. It lives on this layout so any page can open
 * the same drawer, and the address stays shareable and survives a reload.
 */
const authedRoute = createRoute({
  getParentRoute: () => rootRoute,
  id: "_authed",
  validateSearch: (search: Record<string, unknown>): { id?: string | undefined } => ({
    id: text(search.id),
  }),
  beforeLoad: async ({ context, location }) => {
    const user = await context.auth.ensureUser();
    // `href` keeps the query, so a shared link to an open drawer survives the sign-in detour.
    if (!user) throw redirect({ to: "/login", search: { redirect: location.href } });
  },
  component: Shell,
});

const child = <P extends string>(path: P) => ({ getParentRoute: () => authedRoute, path }) as const;

const overviewRoute = createRoute({ ...child("/"), component: OverviewPage });

const devicesRoute = createRoute({
  ...child("/devices"),
  validateSearch: (
    search: Record<string, unknown>,
  ): {
    q?: string | undefined;
    status?: "online" | "offline" | undefined;
    approval?: "pending" | undefined;
    group?: string | undefined;
    tag?: string | undefined;
    owner?: string | undefined;
  } => ({
    q: text(search.q),
    status: search.status === "online" || search.status === "offline" ? search.status : undefined,
    approval: search.approval === "pending" ? "pending" : undefined,
    group: text(search.group),
    tag: text(search.tag),
    owner: text(search.owner),
  }),
  component: DevicesPage,
});

const sessionsRoute = createRoute({
  ...child("/sessions"),
  validateSearch: (
    search: Record<string, unknown>,
  ): { tab?: "active" | "history" | undefined } => ({
    tab: search.tab === "history" ? "history" : undefined,
  }),
  component: SessionsPage,
});

const auditRoute = createRoute({
  ...child("/audit"),
  validateSearch: (
    search: Record<string, unknown>,
  ): {
    type?: string | undefined;
    actor?: string | undefined;
    device?: string | undefined;
    from?: string | undefined;
    to?: string | undefined;
  } => ({
    type: text(search.type),
    actor: text(search.actor),
    device: text(search.device),
    from: text(search.from),
    to: text(search.to),
  }),
  component: AuditPage,
});

const loginLogsRoute = createRoute({
  ...child("/login-logs"),
  validateSearch: (
    search: Record<string, unknown>,
  ): {
    username?: string | undefined;
    ip?: string | undefined;
    result?: string | undefined;
    from?: string | undefined;
    to?: string | undefined;
  } => ({
    username: text(search.username),
    ip: text(search.ip),
    result: text(search.result),
    from: text(search.from),
    to: text(search.to),
  }),
  component: LoginLogsPage,
});

const groupsRoute = createRoute({ ...child("/groups"), component: GroupsPage });
const usersRoute = createRoute({ ...child("/users"), component: UsersPage });

const addressBooksRoute = createRoute({
  ...child("/address-books"),
  validateSearch: (search: Record<string, unknown>): { book?: string | undefined } => ({
    book: text(search.book),
  }),
  component: AddressBooksPage,
});

const policiesRoute = createRoute({
  ...child("/policies"),
  validateSearch: (search: Record<string, unknown>): { scope?: string | undefined } => ({
    scope: text(search.scope),
  }),
  component: PoliciesPage,
});

const webhooksRoute = createRoute({ ...child("/webhooks"), component: WebhooksPage });
const agentTokensRoute = createRoute({ ...child("/agent-tokens"), component: AgentTokensPage });
const settingsRoute = createRoute({ ...child("/settings"), component: SettingsPage });
const securityRoute = createRoute({ ...child("/security"), component: SecurityPage });

const routeTree = rootRoute.addChildren([
  loginRoute,
  authedRoute.addChildren([
    overviewRoute,
    devicesRoute,
    sessionsRoute,
    auditRoute,
    loginLogsRoute,
    groupsRoute,
    usersRoute,
    addressBooksRoute,
    policiesRoute,
    webhooksRoute,
    agentTokensRoute,
    settingsRoute,
    securityRoute,
  ]),
]);

export function createAppRouter(
  context: RouterContext,
  options: { history?: RouterHistory; basepath?: string } = {},
) {
  return createRouter({
    routeTree,
    context,
    basepath: options.basepath ?? ROUTER_BASEPATH,
    ...(options.history ? { history: options.history } : {}),
    defaultPreload: "intent",
    defaultPendingMs: 400,
  });
}

declare module "@tanstack/react-router" {
  interface Register {
    router: ReturnType<typeof createAppRouter>;
  }
}
