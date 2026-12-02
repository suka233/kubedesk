/** A short, readable name for a `User-Agent` header: "Chrome · macOS". Unknown text is returned as it is. */
export function describeClient(agent: string | null | undefined): string {
  const ua = agent?.trim();
  if (!ua) return "";

  const app = /^KubeDesk(?: [A-Za-z]+)?\/([\w.]+)(?: \(([^)]+)\))?/.exec(ua);
  if (app) return ["KubeDesk", app[1], app[2] && `(${app[2]})`].filter(Boolean).join(" ");

  const browser = /Edg\//.test(ua)
    ? "Edge"
    : /OPR\//.test(ua)
      ? "Opera"
      : /Firefox\//.test(ua)
        ? "Firefox"
        : /Chrome\//.test(ua)
          ? "Chrome"
          : /Version\/[\d.]+.*Safari\//.test(ua)
            ? "Safari"
            : null;
  const system = /iPhone|iPad|iPod/.test(ua)
    ? "iOS"
    : /Android/.test(ua)
      ? "Android"
      : /Windows/.test(ua)
        ? "Windows"
        : /Mac OS X|Macintosh/.test(ua)
          ? "macOS"
          : /Linux|X11/.test(ua)
            ? "Linux"
            : null;
  if (browser) return system ? `${browser} · ${system}` : browser;

  // Scripts and tools usually say who they are before the first slash.
  return ua.length > 40 ? `${ua.slice(0, 39)}…` : ua;
}
