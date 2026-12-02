import { type ApiClient, collectAll, type Device } from "@kubedesk/api-client";

/** One selectable device in the picker, whether it came from an address book or the device list. */
export interface PickItem {
  deviceId: string;
  title: string;
  /** Tags or platform, shown under the title. */
  detail: string;
  /** `null` when the server list did not include the device, so presence is unknown. */
  online: boolean | null;
  platform: string | null;
  source: "book" | "device";
}

export interface PickerData {
  book: PickItem[];
  devices: PickItem[];
}

function deviceTitle(device: Device): string {
  return device.alias?.trim() || device.name || device.id;
}

/**
 * Loads address-book entries and the account's devices. Either source may be missing for an
 * account (for example without the matching scope); only both failing is an error.
 */
export async function loadPickerData(api: ApiClient): Promise<PickerData> {
  const [devicesResult, booksResult] = await Promise.allSettled([
    collectAll((cursor) => api.devices.list({ limit: 200, cursor }), 5),
    loadBookEntries(api),
  ]);
  if (devicesResult.status === "rejected" && booksResult.status === "rejected") {
    throw devicesResult.reason;
  }
  const devices = devicesResult.status === "fulfilled" ? devicesResult.value.items : [];
  const entries = booksResult.status === "fulfilled" ? booksResult.value : [];
  const known = new Map(devices.map((device) => [device.id.toLowerCase(), device]));

  const seen = new Set<string>();
  const book: PickItem[] = [];
  for (const entry of entries) {
    const id = entry.device_id.toLowerCase();
    if (seen.has(id)) continue;
    seen.add(id);
    const device = known.get(id);
    book.push({
      deviceId: entry.device_id,
      title: entry.alias.trim() || (device ? deviceTitle(device) : entry.device_id),
      detail: entry.tags.length > 0 ? entry.tags.join(" · ") : (device?.platform ?? ""),
      online: device ? device.online : null,
      platform: device?.platform ?? null,
      source: "book",
    });
  }
  const others: PickItem[] = devices
    .filter((device) => !seen.has(device.id.toLowerCase()))
    .map((device) => ({
      deviceId: device.id,
      title: deviceTitle(device),
      detail: device.tags.length > 0 ? device.tags.join(" · ") : device.platform,
      online: device.online,
      platform: device.platform,
      source: "device" as const,
    }));
  return { book: sortItems(book), devices: sortItems(others) };
}

async function loadBookEntries(api: ApiClient) {
  const books = await collectAll((cursor) => api.addressBooks.list({ limit: 50, cursor }), 2);
  const lists = await Promise.all(
    books.items
      .slice(0, 10)
      .map((book) =>
        collectAll((cursor) => api.addressBooks.entries.list(book.id, { limit: 200, cursor }), 3),
      ),
  );
  return lists.flatMap((list) => list.items);
}

/** Online devices first, then by name. */
export function sortItems(items: PickItem[]): PickItem[] {
  return [...items].sort((a, b) => {
    const online = Number(b.online === true) - Number(a.online === true);
    return online !== 0 ? online : a.title.localeCompare(b.title);
  });
}

export function filterItems(items: PickItem[], query: string): PickItem[] {
  const needle = query.trim().toLowerCase();
  if (!needle) return items;
  return items.filter((item) =>
    [item.title, item.deviceId, item.detail].some((field) => field.toLowerCase().includes(needle)),
  );
}
