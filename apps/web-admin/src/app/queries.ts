import {
  collectAll,
  type Device,
  type DeviceFilter,
  type Group,
  type User,
} from "@kubedesk/api-client";
import { type QueryKey, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useMemo } from "react";
import { useToast } from "../ui/toast";
import { useApi } from "./context";
import { useDescribeError } from "./errors";

/**
 * Cache keys, grouped so a mutation can invalidate a whole family at once.
 *
 * One key holds one data shape. Paged lists (`useInfiniteQuery`) live under `[family, "list", ...]`;
 * a plain `useQuery` must never reuse such a key, because the two cache different structures.
 */
export const keys = {
  devices: ["devices"] as const,
  deviceList: (filter: DeviceFilter) => ["devices", "list", filter] as const,
  deviceCount: ["devices", "all"] as const,
  groups: ["groups"] as const,
  users: ["users"] as const,
  tags: ["tags"] as const,
  sessions: ["sessions"] as const,
  audit: ["audit"] as const,
  loginLogs: ["login-logs"] as const,
  addressBooks: ["address-books"] as const,
  policies: ["policies"] as const,
  webhooks: ["webhooks"] as const,
  agentTokens: ["agent-tokens"] as const,
  settings: ["settings"] as const,
  serverInfo: ["server-info"] as const,
};

const PAGE = 200;

export function useGroups() {
  const api = useApi();
  return useQuery<Group[]>({
    queryKey: keys.groups,
    queryFn: async () =>
      (await collectAll((cursor) => api.groups.list({ limit: PAGE, cursor }))).items,
  });
}

export function useUsers() {
  const api = useApi();
  return useQuery<User[]>({
    queryKey: keys.users,
    queryFn: async () =>
      (await collectAll((cursor) => api.users.list({ limit: PAGE, cursor }))).items,
  });
}

/** Every device (capped), for pickers and for overview statistics. */
export function useAllDevices(maxPages = 10) {
  const api = useApi();
  return useQuery<{ items: Device[]; truncated: boolean }>({
    queryKey: [...keys.deviceCount, maxPages],
    queryFn: () => collectAll((cursor) => api.devices.list({ limit: PAGE, cursor }), maxPages),
  });
}

/** Lookup tables for rendering ids as names without each page re-fetching. */
export function useNameLookups() {
  const users = useUsers();
  const groups = useGroups();
  return useMemo(
    () => ({
      user: (id: string | undefined) => users.data?.find((u) => u.id === id),
      group: (id: string | null | undefined) => groups.data?.find((g) => g.id === id),
    }),
    [users.data, groups.data],
  );
}

export function deviceLabel(device: Pick<Device, "alias" | "name">): string {
  return device.alias?.trim() || device.name;
}

/**
 * A mutation that invalidates cache families and optionally toasts. Errors are rethrown to the
 * caller (dialogs show them inline); pass `toastError` for fire-and-forget actions.
 */
export function useAction<TVars, TData = unknown>(
  run: (vars: TVars) => Promise<TData>,
  options: { invalidate?: QueryKey[]; success?: string; toastError?: boolean } = {},
) {
  const queryClient = useQueryClient();
  const toast = useToast();
  const describe = useDescribeError();
  return useMutation<TData, Error, TVars>({
    mutationFn: run,
    onSuccess: async () => {
      await Promise.all(
        (options.invalidate ?? []).map((queryKey) => queryClient.invalidateQueries({ queryKey })),
      );
      if (options.success) toast.success(options.success);
    },
    onError: (error) => {
      if (options.toastError) toast.error(describe(error));
    },
  });
}
