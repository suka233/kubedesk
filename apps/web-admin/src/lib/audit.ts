import type { AuditEvent, AuditType } from "@kubedesk/api-client";
import type { Tone } from "../ui/badge";

export const AUDIT_TONE: Record<AuditType, Tone> = {
  login: "success",
  login_failed: "danger",
  session_start: "accent",
  session_end: "neutral",
  file_transfer: "neutral",
  device_registered: "success",
  id_conflict: "warning",
  policy_changed: "accent",
  agent_action: "neutral",
  admin_action: "warning",
};

function show(value: unknown): string {
  if (value === null || value === undefined) return "";
  if (typeof value === "object") return JSON.stringify(value);
  return String(value);
}

/** One-line, language-neutral summary of an event's detail object. */
export function summarizeDetail(
  detail: AuditEvent["detail"],
  formatBytes: (n: number) => string,
): string {
  return Object.entries(detail)
    .map(([key, value]) =>
      typeof value === "number" && /bytes$/.test(key)
        ? `${key}: ${formatBytes(value)}`
        : `${key}: ${show(value)}`,
    )
    .join(" · ");
}
