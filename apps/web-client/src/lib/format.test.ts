import { describe, expect, test } from "vitest";
import { formatBitrate, formatFps, formatRtt, formatSas } from "./format";

describe("formatting", () => {
  test("bitrates use decimal units", () => {
    expect(formatBitrate(0)).toBe("0 kbps");
    expect(formatBitrate(850_400)).toBe("850 kbps");
    expect(formatBitrate(2_450_000)).toBe("2.5 Mbps");
  });

  test("frame rate and round trip are rounded for reading", () => {
    expect(formatFps(29.6)).toBe("30");
    expect(formatFps(Number.NaN)).toBe("0");
    expect(formatRtt(0)).toBe("-");
    expect(formatRtt(4.52)).toBe("4.5 ms");
    expect(formatRtt(48.7)).toBe("49 ms");
  });

  test("the security code is split for reading aloud", () => {
    expect(formatSas("317802")).toBe("317 802");
    expect(formatSas("12")).toBe("12");
  });
});
