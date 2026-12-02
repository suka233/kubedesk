/** "2.4 Mbps", "850 kbps": network rates are decimal, as is conventional for links. */
export function formatBitrate(bitsPerSecond: number): string {
  if (!Number.isFinite(bitsPerSecond) || bitsPerSecond <= 0) return "0 kbps";
  if (bitsPerSecond >= 1_000_000) return `${(bitsPerSecond / 1_000_000).toFixed(1)} Mbps`;
  return `${Math.max(1, Math.round(bitsPerSecond / 1000))} kbps`;
}

export function formatFps(fps: number): string {
  return Number.isFinite(fps) && fps > 0 ? String(Math.round(fps)) : "0";
}

export function formatRtt(rttMs: number): string {
  if (!Number.isFinite(rttMs) || rttMs <= 0) return "-";
  return `${rttMs < 10 ? rttMs.toFixed(1) : Math.round(rttMs)} ms`;
}

/** Splits the six-digit security code in two for reading aloud: "123456" becomes "123 456". */
export function formatSas(code: string): string {
  const digits = code.replace(/\s+/g, "");
  if (digits.length < 4) return digits;
  const half = Math.ceil(digits.length / 2);
  return `${digits.slice(0, half)} ${digits.slice(half)}`;
}
