import { createContext, type ReactNode, useContext, useSyncExternalStore } from "react";
import type { AppServices } from "./services";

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

export function useServices(): AppServices {
  const value = useContext(AppContext);
  if (!value) throw new Error("App services are missing; wrap the tree in <AppProvider>");
  return value;
}

/** The typed API client. */
export function useApi() {
  return useServices().api;
}

/** The connection state, re-rendering whenever the connection changes phase. */
export function useConnection() {
  const { connection } = useServices();
  const state = useSyncExternalStore(connection.subscribe, connection.getSnapshot);
  return { state, manager: connection };
}

/** The signed-in account, if any. */
export function useAccount() {
  const { account } = useServices();
  const snapshot = useSyncExternalStore(account.subscribe, account.getSnapshot);
  return { ...snapshot, store: account };
}
