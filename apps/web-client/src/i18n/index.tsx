import {
  createContext,
  type ReactNode,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
} from "react";
import { chat } from "./messages/chat";
import { collaboration } from "./messages/collaboration";
import { common } from "./messages/common";
import { connect } from "./messages/connect";
import { failures } from "./messages/failures";
import { follow } from "./messages/follow";
import { ink } from "./messages/ink";
import { session } from "./messages/session";

export type Locale = "zh" | "en";

const domains = [common, connect, session, collaboration, follow, ink, chat, failures];

const en = Object.assign({}, ...domains.map((d) => d.en)) as Messages;
const zh = Object.assign({}, ...domains.map((d) => d.zh)) as Messages;

type Messages = Record<MessageKey, string>;
export type MessageKey =
  | keyof typeof common.en
  | keyof typeof connect.en
  | keyof typeof session.en
  | keyof typeof collaboration.en
  | keyof typeof follow.en
  | keyof typeof ink.en
  | keyof typeof chat.en
  | keyof typeof failures.en;

export const dictionaries: Record<Locale, Messages> = { en, zh };

export type Params = Record<string, string | number>;

const STORAGE_KEY = "kd.web.locale";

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

export type Translate = (key: MessageKey, params?: Params) => string;

interface I18nValue {
  locale: Locale;
  setLocale: (locale: Locale) => void;
  t: Translate;
  formatNumber: (value: number) => string;
}

const I18nContext = createContext<I18nValue | null>(null);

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
    const number = new Intl.NumberFormat(locale === "zh" ? "zh-CN" : "en");
    return {
      locale,
      setLocale,
      t: (key, params) => translate(locale, key, params),
      formatNumber: (n) => number.format(n),
    };
  }, [locale, setLocale]);

  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
}

export function useI18n(): I18nValue {
  const value = useContext(I18nContext);
  if (!value) throw new Error("useI18n must be used inside <I18nProvider>");
  return value;
}

export function useT(): Translate {
  return useI18n().t;
}
