import { describe, expect, test } from "vitest";
import { classifyClosed, classifyError, classifyMessage, isRetryable } from "./failures";

describe("connection failure mapping", () => {
  test.each([
    ["browser protocol error: peer is offline", "deviceOffline"],
    ["browser protocol error: peer was not found", "deviceNotFound"],
    ["browser protocol error: connection was rejected", "denied"],
    ["authentication failed", "wrongPassword"],
    ["authentication failed: InvalidCredentials", "wrongPassword"],
    ["authentication failed: Denied", "denied"],
    ["authentication failed: TimedOut", "approvalTimeout"],
    ["authentication failed: RateLimited", "rateLimited"],
    ["authentication failed: UnsupportedMethod", "unsupportedAuth"],
    ["session protocol error: local approval cannot replace password", "passwordRequired"],
    ["Peer verification was cancelled", "verificationCancelled"],
    ["Peer key changed and was not explicitly approved", "keyChangeRejected"],
    ["Server key changed; verify and replace the saved pin out of band", "serverTrust"],
    ["First use over HTTP requires explicit server-key verification", "serverTrust"],
    ["This browser needs WebCodecs in a secure context", "insecureContext"],
    ["No supported video decoder is available", "unsupportedBrowser"],
    [
      "WebAssembly.instantiateStreaming(): Compiling or instantiating WebAssembly module violates the following Content Security policy directive",
      "policyBlocked",
    ],
    ["Key storage upgrade is blocked by another tab", "storage"],
    ["Server registration timed out", "serverUnreachable"],
    ["Discovery failed (502)", "serverUnreachable"],
    ["WebSocket connection failed", "serverUnreachable"],
    ["Connection or peer approval timed out", "timeout"],
    ["WebSocket ended without authenticated Close", "connectionLost"],
    ["peer heartbeat timed out", "connectionLost"],
    ["something nobody planned for", "unknown"],
  ] as const)("%s -> %s", (message, kind) => {
    expect(classifyMessage(message)).toBe(kind);
  });

  test("keeps the original wording for the technical details", () => {
    const failure = classifyError(new Error("authentication failed"));
    expect(failure).toEqual({ kind: "wrongPassword", detail: "authentication failed" });
    expect(classifyError("plain string")).toEqual({ kind: "unknown", detail: "plain string" });
  });

  test("a normal authenticated close is not an error", () => {
    expect(classifyClosed({ reason: "Normal", authenticated: true })).toEqual({
      kind: "ended",
      detail: "Normal",
    });
    expect(classifyClosed({ reason: "IdleTimeout", authenticated: true }).kind).toBe("idleTimeout");
    expect(classifyClosed({ reason: "PermissionDenied", authenticated: true }).kind).toBe("denied");
    expect(classifyClosed({ reason: "AuthFailed", authenticated: true }).kind).toBe(
      "wrongPassword",
    );
  });

  test("only transient problems offer a retry", () => {
    expect(isRetryable("wrongPassword")).toBe(true);
    expect(isRetryable("deviceOffline")).toBe(true);
    expect(isRetryable("insecureContext")).toBe(false);
    expect(isRetryable("serverTrust")).toBe(false);
    expect(isRetryable("policyBlocked")).toBe(false);
  });
});
