import { RECENT_LIMIT } from "../config";

const KEY = "kd.web.recent";

export interface RecentDevice {
  id: string;
  /** The name the device reported when it was last verified. */
  name: string;
}

function isRecent(value: unknown): value is RecentDevice {
  return (
    typeof value === "object" &&
    value !== null &&
    typeof (value as RecentDevice).id === "string" &&
    typeof (value as RecentDevice).name === "string"
  );
}

/** Only device IDs and names are remembered here; passwords never leave memory. */
export function readRecent(storage: Storage | null = safeStorage()): RecentDevice[] {
  try {
    const parsed: unknown = JSON.parse(storage?.getItem(KEY) ?? "[]");
    return Array.isArray(parsed) ? parsed.filter(isRecent).slice(0, RECENT_LIMIT) : [];
  } catch {
    return [];
  }
}

function write(list: RecentDevice[], storage: Storage | null): void {
  try {
    storage?.setItem(KEY, JSON.stringify(list));
  } catch {
    // Not remembering is acceptable.
  }
}

export function rememberDevice(
  device: RecentDevice,
  storage: Storage | null = safeStorage(),
): RecentDevice[] {
  const next = [device, ...readRecent(storage).filter((item) => item.id !== device.id)].slice(
    0,
    RECENT_LIMIT,
  );
  write(next, storage);
  return next;
}

export function forgetDevice(id: string, storage: Storage | null = safeStorage()): RecentDevice[] {
  const next = readRecent(storage).filter((item) => item.id !== id);
  write(next, storage);
  return next;
}

export function clearRecent(storage: Storage | null = safeStorage()): RecentDevice[] {
  write([], storage);
  return [];
}

function safeStorage(): Storage | null {
  try {
    return window.localStorage;
  } catch {
    return null;
  }
}
