import { isApiError } from "@kubedesk/api-client";
import { dictionaries, type Locale, type MessageKey } from "../i18n";

type T = (key: MessageKey) => string;

/**
 * Turns any thrown value into a sentence for the user. Known error codes get a translated
 * message (`error.code.<code>`); otherwise status classes map to generic copy and the
 * server's own message is the last resort.
 */
export function describeError(t: T, locale: Locale, error: unknown): string {
  if (!isApiError(error)) return t("error.generic");
  const codeKey = `error.code.${error.code}`;
  if (codeKey in dictionaries[locale]) return t(codeKey as MessageKey);
  if (error.status === 0) return t("error.network");
  if (error.status === 401) return t("error.unauthorized");
  if (error.status === 403) return t("error.forbidden");
  if (error.status === 404) return t("error.notFound");
  if (error.status >= 500) return t("error.server");
  return error.message || t("error.generic");
}

import { useCallback } from "react";
import { useI18n } from "../i18n";

/** Hook form of `describeError`, bound to the active language. */
export function useDescribeError() {
  const { t, locale } = useI18n();
  return useCallback((error: unknown) => describeError(t, locale, error), [t, locale]);
}
