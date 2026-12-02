import type { CollaborationParticipant } from "@kubedesk/web-sdk";
import type { Translate } from "../../i18n";
import { nameOf } from "../collaboration/labels";

/**
 * What a message's sender is called. The person at the computer has no name of their own, so
 * they go by the device's name, which is what everybody else knows the computer as.
 */
export function senderName(
  sender: CollaborationParticipant,
  deviceName: string,
  t: Translate,
): string {
  if (sender.kind === "local" && deviceName.trim()) return deviceName.trim();
  return nameOf(sender, t);
}

/** The time of day a message was sent, in the viewer's language. */
export function clockTime(sentAtMs: number, locale: "zh" | "en"): string {
  return new Date(sentAtMs).toLocaleTimeString(locale === "zh" ? "zh-CN" : "en", {
    hour: "numeric",
    minute: "2-digit",
  });
}

/** An unread count as it fits on a badge. */
export function badgeText(count: number): string {
  return count > 99 ? "99+" : String(count);
}
