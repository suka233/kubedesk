/**
 * Connection failures arrive from the SDK as plain `Error` messages (or as the `reason` of a
 * close event). This module turns them into a small set of kinds the interface can explain.
 */
export type FailureKind =
  | "deviceOffline"
  | "deviceNotFound"
  | "wrongPassword"
  | "passwordRequired"
  | "denied"
  | "guestInvalid"
  | "approvalTimeout"
  | "rateLimited"
  | "unsupportedAuth"
  | "verificationCancelled"
  | "keyChangeRejected"
  | "timeout"
  | "serverUnreachable"
  | "serverTrust"
  | "insecureContext"
  | "policyBlocked"
  | "unsupportedBrowser"
  | "storage"
  | "connectionLost"
  | "idleTimeout"
  | "protocol"
  | "ended"
  | "unknown";

export interface Failure {
  kind: FailureKind;
  /** The SDK's own wording, shown under "technical details" for support requests. */
  detail: string;
}

/** Whether the person can usefully try again with the same device. */
const RETRYABLE: ReadonlySet<FailureKind> = new Set([
  "deviceOffline",
  "wrongPassword",
  "passwordRequired",
  "approvalTimeout",
  "rateLimited",
  "timeout",
  "serverUnreachable",
  "connectionLost",
  "verificationCancelled",
  "ended",
  "idleTimeout",
  "unknown",
]);

export function isRetryable(kind: FailureKind): boolean {
  return RETRYABLE.has(kind);
}

/** Rules are checked in order; the first pattern that matches the lower-cased message wins. */
const RULES: ReadonlyArray<readonly [RegExp, FailureKind]> = [
  [/peer is offline/, "deviceOffline"],
  [/peer was not found/, "deviceNotFound"],
  [/connection was rejected/, "denied"],
  [/cannot replace password|password required/, "passwordRequired"],
  [/authentication failed: denied|permissiondenied|not permitted/, "denied"],
  [/authentication failed: timedout/, "approvalTimeout"],
  [/ratelimited/, "rateLimited"],
  [/unsupportedmethod/, "unsupportedAuth"],
  [/invalidcredentials|authfailed|authentication failed/, "wrongPassword"],
  [/verification was cancelled|^cancelled$/, "verificationCancelled"],
  [/key changed and was not|peer key changed/, "keyChangeRejected"],
  [/server key|server pin|explicit pin|first use over http|server-key/, "serverTrust"],
  [/content security policy|wasm-unsafe-eval|webassembly/, "policyBlocked"],
  [/secure context|webcodecs/, "insecureContext"],
  [
    /no supported video decoder|decoder repeatedly rejected|decoded dimensions/,
    "unsupportedBrowser",
  ],
  [/key storage|key record|identity storage|key transaction|indexeddb/, "storage"],
  [/idletimeout|idle/, "idleTimeout"],
  [
    /registration timed out|discovery failed|failed to fetch|networkerror|load failed|websocket connection failed|empty discovery|unsupported discovery|invalid websocket|https page requires|secure connections require/,
    "serverUnreachable",
  ],
  [/timed out/, "timeout"],
  [/protocolerror|internalerror|protocol error|invalid|unexpected/, "protocol"],
];

/** Lost connections are not timeouts the person can wait out; give them their own wording. */
const LOST =
  /heartbeat|without an authenticated close|ended without|ended unexpectedly|remained blocked/;

export function classifyMessage(message: string): FailureKind {
  const text = message.toLowerCase();
  if (LOST.test(text)) return "connectionLost";
  for (const [pattern, kind] of RULES) if (pattern.test(text)) return kind;
  return "unknown";
}

/** Classifies whatever was thrown while connecting. */
export function classifyError(error: unknown): Failure {
  const detail = error instanceof Error ? error.message : String(error);
  return { kind: classifyMessage(detail), detail };
}

/**
 * Classifies a close event. A normal authenticated close is not a failure at all, so it maps to
 * `ended`; every other reason is explained like an error.
 */
export function classifyClosed(info: { reason: string; authenticated: boolean }): Failure {
  if (info.authenticated && /^normal$/i.test(info.reason)) {
    return { kind: "ended", detail: info.reason };
  }
  return { kind: classifyMessage(info.reason), detail: info.reason };
}
