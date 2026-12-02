/** What this page's browser can do. Kept separate from the DOM so tests can pass any environment. */
export interface Capabilities {
  secureContext: boolean;
  webCodecs: boolean;
  indexedDb: boolean;
}

export type CapabilityProblem = "insecureContext" | "noWebCodecs" | "noIndexedDb";

interface EnvironmentLike {
  isSecureContext?: boolean;
  VideoDecoder?: unknown;
  indexedDB?: unknown;
}

export function detectCapabilities(env: EnvironmentLike = globalThis): Capabilities {
  return {
    secureContext: env.isSecureContext === true,
    webCodecs: typeof env.VideoDecoder === "function",
    indexedDb: env.indexedDB !== undefined && env.indexedDB !== null,
  };
}

/**
 * The first reason a connection cannot work here, or `null`. Plain http outside localhost comes
 * first because it is the usual cause of the other two.
 */
export function capabilityProblem(capabilities: Capabilities): CapabilityProblem | null {
  if (!capabilities.secureContext) return "insecureContext";
  if (!capabilities.webCodecs) return "noWebCodecs";
  if (!capabilities.indexedDb) return "noIndexedDb";
  return null;
}
