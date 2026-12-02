import { describe, expect, test } from "vitest";
import { capabilityProblem, detectCapabilities } from "./capabilities";

const full = { isSecureContext: true, VideoDecoder: class {}, indexedDB: {} };

describe("browser capability check", () => {
  test("a modern browser on https has no problem", () => {
    expect(capabilityProblem(detectCapabilities(full))).toBeNull();
  });

  test("plain http outside localhost is reported before anything else", () => {
    const env = { isSecureContext: false, indexedDB: {} };
    expect(capabilityProblem(detectCapabilities(env))).toBe("insecureContext");
  });

  test("a secure page without WebCodecs is reported", () => {
    expect(capabilityProblem(detectCapabilities({ ...full, VideoDecoder: undefined }))).toBe(
      "noWebCodecs",
    );
  });

  test("blocked IndexedDB is reported", () => {
    expect(capabilityProblem(detectCapabilities({ ...full, indexedDB: null }))).toBe("noIndexedDb");
  });
});
