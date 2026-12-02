/** Small synchronous event dispatcher with isolated listener failures. */
export class Events<T extends object> {
  private readonly listeners = new Map<keyof T, Set<(value: unknown) => void>>();

  on<K extends keyof T>(name: K, listener: (value: T[K]) => void): () => void {
    const wrapped = (value: unknown) => listener(value as T[K]);
    const listeners = this.listeners.get(name) ?? new Set();
    listeners.add(wrapped);
    this.listeners.set(name, listeners);
    return () => {
      listeners.delete(wrapped);
      if (listeners.size === 0) this.listeners.delete(name);
    };
  }

  emit<K extends keyof T>(name: K, value: T[K]): void {
    for (const listener of [...(this.listeners.get(name) ?? [])]) {
      try {
        listener(value);
      } catch (error) {
        globalThis.reportError?.(error);
      }
    }
  }

  clear(): void {
    this.listeners.clear();
  }
}
