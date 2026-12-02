import * as RadixDialog from "@radix-ui/react-dialog";
import { useQueryClient } from "@tanstack/react-query";
import { Link, Outlet, useNavigate, useRouter, useRouterState } from "@tanstack/react-router";
import {
  BookUser,
  Clock3,
  Gauge,
  KeyRound,
  Lock,
  LogIn,
  LogOut,
  Menu,
  Monitor,
  ScrollText,
  Settings,
  ShieldAlert,
  ShieldCheck,
  Terminal,
  Users,
  Webhook,
  Workflow,
  X,
} from "lucide-react";
import { type ReactNode, useEffect, useState } from "react";
import { useAuthActions, useAuthState, useCurrentUser } from "../app/context";
import { BRAND_NAME, SCAN_SESSION_WARNING_SECONDS } from "../config";
import { type MessageKey, useT } from "../i18n";
import { cx } from "../lib/cx";
import { formatClock, useCountdown } from "../lib/use-countdown";
import { DeviceDrawerHost } from "../pages/device-drawer";
import { Button, buttonClass, IconButton } from "../ui/button";
import { LanguageSwitch, ThemeSwitch } from "./preferences";

interface NavItem {
  to:
    | "/"
    | "/devices"
    | "/sessions"
    | "/audit"
    | "/login-logs"
    | "/groups"
    | "/users"
    | "/address-books"
    | "/policies"
    | "/webhooks"
    | "/agent-tokens"
    | "/settings"
    | "/security";
  label: MessageKey;
  icon: ReactNode;
}

const icon = "size-[18px]";

const NAV: Array<{ title: MessageKey; items: NavItem[] }> = [
  {
    title: "nav.section.monitor",
    items: [
      { to: "/", label: "nav.overview", icon: <Gauge className={icon} aria-hidden /> },
      { to: "/devices", label: "nav.devices", icon: <Monitor className={icon} aria-hidden /> },
      { to: "/sessions", label: "nav.sessions", icon: <Terminal className={icon} aria-hidden /> },
      { to: "/audit", label: "nav.audit", icon: <ScrollText className={icon} aria-hidden /> },
      {
        to: "/login-logs",
        label: "nav.loginLogs",
        icon: <LogIn className={icon} aria-hidden />,
      },
    ],
  },
  {
    title: "nav.section.manage",
    items: [
      { to: "/groups", label: "nav.groups", icon: <Workflow className={icon} aria-hidden /> },
      { to: "/users", label: "nav.users", icon: <Users className={icon} aria-hidden /> },
      {
        to: "/address-books",
        label: "nav.addressBooks",
        icon: <BookUser className={icon} aria-hidden />,
      },
      {
        to: "/policies",
        label: "nav.policies",
        icon: <ShieldCheck className={icon} aria-hidden />,
      },
    ],
  },
  {
    title: "nav.section.integrations",
    items: [
      { to: "/webhooks", label: "nav.webhooks", icon: <Webhook className={icon} aria-hidden /> },
      {
        to: "/agent-tokens",
        label: "nav.agentTokens",
        icon: <KeyRound className={icon} aria-hidden />,
      },
    ],
  },
  {
    title: "nav.section.system",
    items: [
      { to: "/settings", label: "nav.settings", icon: <Settings className={icon} aria-hidden /> },
      { to: "/security", label: "nav.security", icon: <Lock className={icon} aria-hidden /> },
    ],
  },
];

/**
 * The app icon. It shows the generated `public/favicon.svg` (a 16-cell pixel grid, so 32 or 48
 * pixels keep its edges hard), which means a new icon needs no change here. The URL goes through
 * the base path because the console is served under `/admin/`.
 */
export function BrandMark({ className }: { className?: string }) {
  return (
    <img
      src={`${import.meta.env.BASE_URL}favicon.svg`}
      alt=""
      aria-hidden
      draggable={false}
      className={cx("size-8 shrink-0 select-none", className)}
    />
  );
}

function Brand() {
  const t = useT();
  return (
    <div className="flex items-center gap-2.5 px-2">
      <BrandMark />
      <div className="min-w-0 leading-tight">
        <p className="truncate text-sm font-semibold text-fg">{BRAND_NAME}</p>
        <p className="truncate text-xs text-muted">{t("shell.consoleSuffix")}</p>
      </div>
    </div>
  );
}

function Navigation({ onNavigate }: { onNavigate?: () => void }) {
  const t = useT();
  return (
    <nav
      aria-label={t("shell.navigation")}
      className="scroll-thin flex-1 overflow-y-auto px-3 py-2"
    >
      {NAV.map((section) => (
        <div key={section.title} className="mb-4">
          <p className="px-2 pb-1 text-[11px] font-semibold uppercase tracking-wider text-faint">
            {t(section.title)}
          </p>
          <ul className="m-0 flex list-none flex-col gap-0.5 p-0">
            {section.items.map((item) => (
              <li key={item.to}>
                <Link
                  to={item.to}
                  onClick={onNavigate}
                  activeOptions={{ exact: item.to === "/" }}
                  className="group flex h-9 items-center gap-2.5 rounded-md px-2.5 text-sm font-medium text-muted transition-colors hover:bg-surface-2 hover:text-fg data-[status=active]:bg-accent-soft data-[status=active]:text-accent-text"
                >
                  {item.icon}
                  {t(item.label)}
                </Link>
              </li>
            ))}
          </ul>
        </div>
      ))}
    </nav>
  );
}

/** Ends the session and returns to the sign-in page. */
function useSignOut() {
  const auth = useAuthActions();
  const queryClient = useQueryClient();
  const navigate = useNavigate();
  return async () => {
    await auth.logout().catch(() => undefined);
    queryClient.clear();
    await navigate({ to: "/login", search: {} });
  };
}

function SidebarFooter() {
  const t = useT();
  const user = useCurrentUser();
  const { scan } = useAuthState();
  const signOut = useSignOut();

  const name = user?.display_name || user?.username || "";
  return (
    <div className="flex flex-col gap-3 border-t border-line p-3">
      <div className="flex flex-wrap items-center gap-2">
        <ThemeSwitch />
        <LanguageSwitch />
      </div>
      {scan ? <ScanSessionChip expiresAt={scan.expiresAt} /> : null}
      <div className="flex items-center gap-2.5 rounded-md bg-surface-2 p-2">
        <span
          aria-hidden
          className="grid size-8 shrink-0 place-items-center rounded-full bg-accent-soft text-sm font-semibold text-accent-text"
        >
          {name.slice(0, 1).toUpperCase()}
        </span>
        <div className="min-w-0 flex-1 leading-tight">
          <p className="truncate text-[13px] font-medium text-fg">{name}</p>
          <p className="truncate text-xs text-muted">{user ? `@${user.username}` : ""}</p>
        </div>
        <IconButton
          size="sm"
          label={t("shell.signOut")}
          onClick={() => void signOut()}
          icon={<LogOut className="size-4" aria-hidden />}
        />
      </div>
    </div>
  );
}

/** Time left in a session that came from a scan, which cannot be renewed. */
function ScanSessionChip({ expiresAt }: { expiresAt: number }) {
  const t = useT();
  const left = useCountdown(expiresAt);
  const soon = left <= SCAN_SESSION_WARNING_SECONDS;
  return (
    <p
      className={cx(
        "tabular flex items-center gap-2 rounded-md px-2.5 py-1.5 text-xs font-medium",
        soon ? "bg-warning-soft text-warning" : "bg-surface-2 text-muted",
      )}
    >
      <Clock3 className="size-3.5 shrink-0" aria-hidden />
      {t("shell.scan.chip", { time: formatClock(left) })}
    </p>
  );
}

/** Appears for the last minutes of a scan session, with a way to scan again right away. */
function ScanSessionBanner() {
  const { scan } = useAuthState();
  return scan ? <ExpiryWarning expiresAt={scan.expiresAt} /> : null;
}

function ExpiryWarning({ expiresAt }: { expiresAt: number }) {
  const t = useT();
  const signOut = useSignOut();
  const left = useCountdown(expiresAt);
  if (left > SCAN_SESSION_WARNING_SECONDS) return null;
  return (
    <div className="sticky top-14 z-20 flex flex-wrap items-center gap-x-4 gap-y-2 border-b border-warning/30 bg-warning-soft px-4 py-2.5 text-[13px] text-warning sm:px-6 lg:top-0 lg:px-8">
      {/* The countdown changes every second, so assistive tech gets one steady sentence instead. */}
      <p role="alert" className="sr-only">
        {t("shell.scan.expiringSoon")}
      </p>
      <p aria-hidden className="tabular flex min-w-0 flex-1 items-center gap-2 font-medium">
        <Clock3 className="size-4 shrink-0" aria-hidden />
        {t("shell.scan.expiring", { time: formatClock(left) })}
      </p>
      <Button size="sm" variant="secondary" onClick={() => void signOut()}>
        {t("shell.scan.rescan")}
      </Button>
    </div>
  );
}

/**
 * Reminds an administrator whose account has no two-step verification that, without it, a
 * phone cannot approve admin sign-ins from outside the network. It stays until it is turned on.
 */
function TwoStepBanner() {
  const t = useT();
  const user = useCurrentUser();
  const pathname = useRouterState({ select: (s) => s.location.pathname });
  if (user?.role !== "admin" || user.totp_enabled) return null;
  const onSecurityPage = pathname.endsWith("/security");
  return (
    <section
      aria-label={t("shell.twoStep.title")}
      className="flex flex-wrap items-center gap-x-4 gap-y-2 border-b border-warning/30 bg-warning-soft px-4 py-2.5 text-[13px] text-warning sm:px-6 lg:px-8"
    >
      <p className="flex min-w-0 flex-1 basis-72 items-start gap-2">
        <ShieldAlert className="mt-0.5 size-4 shrink-0" aria-hidden />
        <span>
          <strong className="font-semibold">{t("shell.twoStep.title")}</strong>
          <span className="mx-1.5 opacity-60" aria-hidden>
            ·
          </span>
          {t("shell.twoStep.message")}
        </span>
      </p>
      {onSecurityPage ? null : (
        <Link to="/security" className={buttonClass("secondary", "sm")}>
          {t("shell.twoStep.action")}
        </Link>
      )}
    </section>
  );
}

/** Authenticated layout: sidebar on wide screens, an off-canvas drawer on narrow ones. */
export function Shell() {
  const t = useT();
  const user = useCurrentUser();
  const navigate = useNavigate();
  const pathname = useRouterState({ select: (s) => s.location.pathname });
  const router = useRouter();
  const [menuOpen, setMenuOpen] = useState(false);

  // Sign-out elsewhere, a rejected refresh token or the end of a scan session clears the user:
  // send them to sign in. The address is read once, here, not tracked: the sign-in page's own
  // address must never become the place to return to.
  useEffect(() => {
    if (!user) {
      void navigate({ to: "/login", search: { redirect: router.state.location.href } });
    }
  }, [user, navigate, router]);

  // biome-ignore lint/correctness/useExhaustiveDependencies: close the drawer whenever the route changes
  useEffect(() => {
    setMenuOpen(false);
  }, [pathname]);

  return (
    <div className="min-h-dvh lg:grid lg:grid-cols-[15rem_minmax(0,1fr)]">
      <a
        href="#main"
        className="sr-only z-[70] rounded-md bg-accent px-3 py-2 text-accent-fg focus:not-sr-only focus:fixed focus:left-3 focus:top-3"
      >
        {t("shell.skip")}
      </a>

      <aside className="sticky top-0 hidden h-dvh flex-col border-r border-line bg-surface lg:flex">
        <div className="flex h-14 items-center border-b border-line px-3">
          <Brand />
        </div>
        <Navigation />
        <SidebarFooter />
      </aside>

      <div className="flex min-w-0 flex-col">
        <div className="sticky top-0 z-30 flex h-14 items-center gap-2 border-b border-line bg-surface/90 px-3 backdrop-blur lg:hidden">
          <IconButton
            label={t("shell.openMenu")}
            onClick={() => setMenuOpen(true)}
            icon={<Menu className="size-5" aria-hidden />}
          />
          <Brand />
        </div>

        <RadixDialog.Root open={menuOpen} onOpenChange={setMenuOpen}>
          <RadixDialog.Portal>
            <RadixDialog.Overlay className="fixed inset-0 z-40 bg-overlay animate-[kd-fade-in_150ms_ease-out]" />
            <RadixDialog.Content
              aria-describedby={undefined}
              className="fixed inset-y-0 left-0 z-50 flex w-72 max-w-[85vw] flex-col bg-surface shadow-pop animate-[kd-slide-in-left_180ms_ease-out]"
            >
              <RadixDialog.Title className="sr-only">{t("shell.navigation")}</RadixDialog.Title>
              <div className="flex h-14 items-center justify-between border-b border-line px-3">
                <Brand />
                <RadixDialog.Close asChild>
                  <IconButton
                    label={t("shell.closeMenu")}
                    icon={<X className="size-5" aria-hidden />}
                  />
                </RadixDialog.Close>
              </div>
              <Navigation onNavigate={() => setMenuOpen(false)} />
              <SidebarFooter />
            </RadixDialog.Content>
          </RadixDialog.Portal>
        </RadixDialog.Root>

        <TwoStepBanner />
        <ScanSessionBanner />
        <main
          id="main"
          className="mx-auto w-full max-w-[84rem] flex-1 px-4 py-6 sm:px-6 lg:px-8 lg:py-8"
        >
          <Outlet />
        </main>
        <DeviceDrawerHost />
      </div>
    </div>
  );
}
