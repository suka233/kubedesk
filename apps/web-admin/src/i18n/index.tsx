import {
  createContext,
  type ReactNode,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
} from "react";
import { access } from "./messages/access";
import { addressBooks } from "./messages/address-books";
import { agentTokens } from "./messages/agent-tokens";
import { audit } from "./messages/audit";
import { auth } from "./messages/auth";
import { common } from "./messages/common";
import { devices } from "./messages/devices";
import { groups } from "./messages/groups";
import { overview } from "./messages/overview";
import { policies } from "./messages/policies";
import { sessions } from "./messages/sessions";
import { settings } from "./messages/settings";
import { users } from "./messages/users";
import { webhooks } from "./messages/webhooks";

export type Locale = "zh" | "en";

const domains = [
  common,
  auth,
  access,
  overview,
  devices,
  groups,
  users,
  addressBooks,
  policies,
  sessions,
  audit,
  webhooks,
  agentTokens,
  settings,
];

const en = Object.assign({}, ...domains.map((d) => d.en)) as Messages;
const zh = Object.assign({}, ...domains.map((d) => d.zh)) as Messages;

type Messages = Record<MessageKey, string>;
export type MessageKey =
  | keyof typeof common.en
  | keyof typeof auth.en
  | keyof typeof access.en
  | keyof typeof overview.en
  | keyof typeof devices.en
  | keyof typeof groups.en
  | keyof typeof users.en
  | keyof typeof addressBooks.en
  | keyof typeof policies.en
  | keyof typeof sessions.en
  | keyof typeof audit.en
  | keyof typeof webhooks.en
  | keyof typeof agentTokens.en
  | keyof typeof settings.en;

export const dictionaries: Record<Locale, Messages> = { en, zh };

export type Params = Record<string, string | number>;

const STORAGE_KEY = "kd.admin.locale";

export function detectLocale(): Locale {
  try {
    const saved = localStorage.getItem(STORAGE_KEY);
    if (saved === "zh" || saved === "en") return saved;
  } catch {
    // Storage can be unavailable; fall through to the browser language.
  }
  const languages =
    typeof navigator === "undefined" ? [] : [...navigator.languages, navigator.language];
  return languages.some((l) => l?.toLowerCase().startsWith("zh")) ? "zh" : "en";
}

export function translate(locale: Locale, key: MessageKey, params?: Params): string {
  const template = dictionaries[locale][key] ?? dictionaries.en[key] ?? key;
  if (!params) return template;
  return template.replace(/\{(\w+)\}/g, (match, name: string) =>
    name in params ? String(params[name]) : match,
  );
}

interface I18nValue {
  locale: Locale;
  setLocale: (locale: Locale) => void;
  t: (key: MessageKey, params?: Params) => string;
  /** Absolute date and time in the viewer's local zone. */
  formatDateTime: (iso: string | null | undefined) => string;
  /** Calendar date only. */
  formatDate: (iso: string | null | undefined) => string;
  /** "3 minutes ago" style text; falls back to the date for old values. */
  formatRelative: (iso: string | null | undefined) => string;
  formatNumber: (value: number) => string;
  formatBytes: (bytes: number) => string;
  formatDuration: (seconds: number) => string;
}

const I18nContext = createContext<I18nValue | null>(null);

const RELATIVE_UNITS: Array<[Intl.RelativeTimeFormatUnit, number]> = [
  ["year", 31_536_000],
  ["month", 2_592_000],
  ["day", 86_400],
  ["hour", 3_600],
  ["minute", 60],
  ["second", 1],
];

export function I18nProvider({ children, initial }: { children: ReactNode; initial?: Locale }) {
  const [locale, setLocaleState] = useState<Locale>(() => initial ?? detectLocale());

  const setLocale = useCallback((next: Locale) => {
    setLocaleState(next);
    try {
      localStorage.setItem(STORAGE_KEY, next);
    } catch {
      // Not persisting is acceptable.
    }
  }, []);

  useEffect(() => {
    document.documentElement.lang = locale === "zh" ? "zh-CN" : "en";
  }, [locale]);

  const value = useMemo<I18nValue>(() => {
    const tag = locale === "zh" ? "zh-CN" : "en";
    const dateTime = new Intl.DateTimeFormat(tag, {
      year: "numeric",
      month: "short",
      day: "numeric",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hour12: false,
    });
    const dateOnly = new Intl.DateTimeFormat(tag, {
      year: "numeric",
      month: "short",
      day: "numeric",
    });
    const relative = new Intl.RelativeTimeFormat(tag, { numeric: "auto" });
    const number = new Intl.NumberFormat(tag);
    const t = (key: MessageKey, params?: Params) => translate(locale, key, params);

    return {
      locale,
      setLocale,
      t,
      formatDateTime: (iso) => (iso ? dateTime.format(new Date(iso)) : "-"),
      formatDate: (iso) => (iso ? dateOnly.format(new Date(iso)) : "-"),
      formatRelative: (iso) => {
        if (!iso) return "-";
        const seconds = (new Date(iso).getTime() - Date.now()) / 1000;
        const abs = Math.abs(seconds);
        if (abs > 31 * 86_400) return dateTime.format(new Date(iso));
        const [unit, size] = RELATIVE_UNITS.find(([, s]) => abs >= s) ?? ["second", 1];
        return relative.format(Math.round(seconds / size), unit);
      },
      formatNumber: (value) => number.format(value),
      formatBytes: (bytes) => {
        if (bytes < 1024) return `${bytes} B`;
        const units = ["KB", "MB", "GB", "TB"];
        let value = bytes / 1024;
        let i = 0;
        while (value >= 1024 && i < units.length - 1) {
          value /= 1024;
          i++;
        }
        return `${value.toFixed(value >= 100 ? 0 : 1)} ${units[i]}`;
      },
      formatDuration: (seconds) => {
        const s = Math.max(0, Math.round(seconds));
        const h = Math.floor(s / 3600);
        const m = Math.floor((s % 3600) / 60);
        if (h > 0) return `${h}h ${String(m).padStart(2, "0")}m`;
        if (m > 0) return `${m}m ${String(s % 60).padStart(2, "0")}s`;
        return `${s}s`;
      },
    };
  }, [locale, setLocale]);

  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
}

export function useI18n(): I18nValue {
  const value = useContext(I18nContext);
  if (!value) throw new Error("useI18n must be used inside <I18nProvider>");
  return value;
}

export function useT() {
  return useI18n().t;
}
