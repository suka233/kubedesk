import { QueryClientProvider } from "@tanstack/react-query";
import { RouterProvider } from "@tanstack/react-router";
import { useEffect, useMemo } from "react";
import { BRAND_NAME } from "../config";
import { I18nProvider, type Locale } from "../i18n";
import { ToastProvider } from "../ui/toast";
import { AppProvider } from "./context";
import type { AppServices } from "./create-app";
import { createAppRouter } from "./router";
import { ThemeProvider } from "./theme";

/** The whole application. Tests pass their own services and router options. */
export function App({
  services,
  locale,
  router: routerOptions,
}: {
  services: AppServices;
  locale?: Locale;
  router?: Parameters<typeof createAppRouter>[1];
}) {
  const router = useMemo(
    () => createAppRouter({ auth: services.auth }, routerOptions),
    [services.auth, routerOptions],
  );

  useEffect(() => {
    document.title = BRAND_NAME;
  }, []);

  return (
    <ThemeProvider>
      <I18nProvider {...(locale ? { initial: locale } : {})}>
        <QueryClientProvider client={services.queryClient}>
          <AppProvider services={services}>
            <ToastProvider>
              <RouterProvider router={router} />
            </ToastProvider>
          </AppProvider>
        </QueryClientProvider>
      </I18nProvider>
    </ThemeProvider>
  );
}
