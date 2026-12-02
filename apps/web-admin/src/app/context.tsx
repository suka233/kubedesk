import { createContext, type ReactNode, useContext, useSyncExternalStore } from "react";
import type { AppServices } from "./create-app";

const AppContext = createContext<AppServices | null>(null);

export function AppProvider({
  services,
  children,
}: {
  services: AppServices;
  children: ReactNode;
}) {
  return <AppContext.Provider value={services}>{children}</AppContext.Provider>;
}

function useServices(): AppServices {
  const value = useContext(AppContext);
  if (!value) throw new Error("App services are missing; wrap the tree in <AppProvider>");
  return value;
}

/** The typed API client. */
export function useApi() {
  return useServices().api;
}

/** The signed-in admin. Only valid below the authenticated layout. */
export function useCurrentUser() {
  const { auth } = useServices();
  const snapshot = useSyncExternalStore(auth.subscribe, auth.getSnapshot);
  return snapshot.user;
}

/** Who is signed in, whether the session came from a scan, and why they were signed out. */
export function useAuthState() {
  const { auth } = useServices();
  return useSyncExternalStore(auth.subscribe, auth.getSnapshot);
}

export function useAuthActions() {
  return useServices().auth;
}
