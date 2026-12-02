import { QueryClientProvider } from "@tanstack/react-query";
import { RouterProvider } from "@tanstack/react-router";
import { useEffect, useMemo } from "react";
import { BRAND_NAME } from "../config";
import { I18nProvider, type Locale } from "../i18n";
import { AppProvider } from "./context";
import { createAppRouter } from "./router";
import type { AppServices } from "./services";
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
    () => createAppRouter({ connection: services.connection }, routerOptions),
    [services.connection, routerOptions],
  );

  useEffect(() => {
    document.title = BRAND_NAME;
  }, []);

  return (
    <ThemeProvider>
      <I18nProvider {...(locale ? { initial: locale } : {})}>
        <QueryClientProvider client={services.queryClient}>
          <AppProvider services={services}>
            <RouterProvider router={router} />
          </AppProvider>
        </QueryClientProvider>
      </I18nProvider>
    </ThemeProvider>
  );
}
