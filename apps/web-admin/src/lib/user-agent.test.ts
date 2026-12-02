import { describe, expect, test } from "vitest";
import { describeClient } from "./user-agent";

describe("describeClient", () => {
  test("names the browser and the system", () => {
    expect(
      describeClient(
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
      ),
    ).toBe("Chrome · macOS");
    expect(
      describeClient(
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
      ),
    ).toBe("Safari · iOS");
    expect(
      describeClient(
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:128.0) Gecko/20100101 Firefox/128.0",
      ),
    ).toBe("Firefox · Windows");
  });

  test("recognises the apps and keeps tool names", () => {
    expect(describeClient("KubeDesk/0.1 (macOS)")).toBe("KubeDesk 0.1 (macOS)");
    expect(describeClient("python-requests/2.32.3")).toBe("python-requests/2.32.3");
  });

  test("copes with nothing at all", () => {
    expect(describeClient(null)).toBe("");
    expect(describeClient("  ")).toBe("");
  });
});
