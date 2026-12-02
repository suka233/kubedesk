import type { CollaborationParticipant } from "@kubedesk/web-sdk";
import { Bot, Globe, Laptop, type LucideIcon, Monitor, Smartphone, Terminal } from "lucide-react";
import type { MessageKey, Translate } from "../../i18n";

type Platform = CollaborationParticipant["platform"];

const PLATFORM_KEYS: Record<Platform, MessageKey> = {
  windows: "collab.platform.windows",
  macos: "collab.platform.macos",
  linux: "collab.platform.linux",
  android: "collab.platform.android",
  ios: "collab.platform.ios",
  web: "collab.platform.web",
  cli: "collab.platform.cli",
  unknown: "collab.platform.unknown",
};

const PLATFORM_ICONS: Record<Platform, LucideIcon> = {
  windows: Monitor,
  macos: Laptop,
  linux: Monitor,
  android: Smartphone,
  ios: Smartphone,
  web: Globe,
  cli: Terminal,
  unknown: Monitor,
};

export function platformLabel(platform: Platform, t: Translate): string {
  return t(PLATFORM_KEYS[platform] ?? PLATFORM_KEYS.unknown);
}

export function platformIcon(participant: CollaborationParticipant): LucideIcon {
  return participant.kind === "agent" ? Bot : (PLATFORM_ICONS[participant.platform] ?? Monitor);
}

/** What to call a participant: the person at the computer has no useful name of their own. */
export function nameOf(participant: CollaborationParticipant, t: Translate): string {
  if (participant.kind === "local") return t("collab.localName");
  return participant.displayName.trim() || t("collab.unnamed");
}

const SHARED_KEYS: Record<string, MessageKey> = {
  matchWindow: "collab.shared.matchWindow",
  virtualDisplay: "collab.shared.virtualDisplay",
  switchDirection: "collab.shared.switchDirection",
  lockScreen: "collab.shared.lockScreen",
  logout: "collab.shared.logout",
  restart: "collab.shared.restart",
};

/** The sentence for a shared action; anything this version does not know gets a general one. */
export function sharedActionKey(action: string | null): MessageKey {
  return (action && SHARED_KEYS[action]) || "collab.shared.other";
}
