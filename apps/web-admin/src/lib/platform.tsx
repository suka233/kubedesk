import { Globe, Laptop, Monitor, Smartphone, Terminal } from "lucide-react";
import type { ReactNode } from "react";
import type { MessageKey } from "../i18n";

const ICONS: Record<string, (className: string) => ReactNode> = {
  windows: (c) => <Monitor className={c} aria-hidden />,
  macos: (c) => <Laptop className={c} aria-hidden />,
  linux: (c) => <Terminal className={c} aria-hidden />,
  android: (c) => <Smartphone className={c} aria-hidden />,
  ios: (c) => <Smartphone className={c} aria-hidden />,
  web: (c) => <Globe className={c} aria-hidden />,
};

export function platformIcon(platform: string, className = "size-4"): ReactNode {
  return (ICONS[platform] ?? ICONS.windows)?.(className);
}

const KNOWN = new Set(["windows", "macos", "linux", "android", "ios", "web"]);

/** Translation key for a platform, or null for ones this console does not know by name. */
export function platformKey(platform: string): MessageKey | null {
  return KNOWN.has(platform) ? (`platform.${platform}` as MessageKey) : null;
}
