import type { KeyStorage } from "./types";

/** Compares public keys and identity records without changing their contents. */
export function equalBytes(a: Uint8Array | undefined, b: Uint8Array | undefined): boolean {
  return a === undefined || b === undefined
    ? a === b
    : a.length === b.length && a.every((value, i) => value === b[i]);
}

function storedBytes(value: unknown): Uint8Array | undefined {
  if (value === undefined) return undefined;
  if (value instanceof Uint8Array && value.length === 32) return new Uint8Array(value);
  throw new Error("Invalid key record in browser storage");
}

/** IndexedDB persistence with transactional identity creation and TOFU replacement. */
export class IndexedDbKeyStorage implements KeyStorage {
  private readonly database: Promise<IDBDatabase>;

  constructor(name = "kubedesk-web-keys") {
    this.database = new Promise((resolve, reject) => {
      const request = indexedDB.open(name, 1);
      request.onupgradeneeded = () => request.result.createObjectStore("keys");
      request.onsuccess = () => {
        request.result.onversionchange = () => request.result.close();
        resolve(request.result);
      };
      request.onerror = () => reject(request.error ?? new Error("Cannot open key storage"));
      request.onblocked = () => reject(new Error("Key storage upgrade is blocked by another tab"));
    });
  }

  async get(key: string): Promise<Uint8Array | undefined> {
    const database = await this.database;
    return new Promise((resolve, reject) => {
      const request = database.transaction("keys").objectStore("keys").get(key);
      request.onsuccess = () => {
        try {
          resolve(storedBytes(request.result));
        } catch (error) {
          reject(error);
        }
      };
      request.onerror = () => reject(request.error);
    });
  }

  async compareAndSet(
    key: string,
    expected: Uint8Array | undefined,
    value: Uint8Array,
  ): Promise<boolean> {
    if (value.length !== 32) throw new Error("A key must contain 32 bytes");
    const database = await this.database;
    return new Promise((resolve, reject) => {
      const transaction = database.transaction("keys", "readwrite");
      const store = transaction.objectStore("keys");
      let changed = false;
      const request = store.get(key);
      request.onsuccess = () => {
        try {
          if (equalBytes(storedBytes(request.result), expected)) {
            store.put(new Uint8Array(value), key);
            changed = true;
          }
        } catch (error) {
          transaction.abort();
          reject(error);
        }
      };
      transaction.oncomplete = () => resolve(changed);
      transaction.onerror = () => reject(transaction.error);
      transaction.onabort = () => reject(transaction.error ?? new Error("Key transaction aborted"));
    });
  }

  async close(): Promise<void> {
    (await this.database).close();
  }
}

/** Returns one stable seed even when several tabs create the identity concurrently. */
export async function identitySeed(storage: KeyStorage): Promise<Uint8Array> {
  const key = "identity-seed";
  const existing = await storage.get(key);
  if (existing) return new Uint8Array(existing);
  const seed = crypto.getRandomValues(new Uint8Array(32));
  if (await storage.compareAndSet(key, undefined, new Uint8Array(seed))) return seed;
  seed.fill(0);
  const winner = await storage.get(key);
  if (!winner) throw new Error("Identity storage changed during creation");
  return new Uint8Array(winner);
}
