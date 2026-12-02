import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, test } from "vitest";
import {
  contrastRatio,
  identityStyle,
  LOCAL_COLORS,
  PARTICIPANT_COLORS,
  paletteSlot,
  participantStyle,
  readableOn,
} from "./colors";

const stylesheet = readFileSync(resolve(import.meta.dirname, "../../styles.css"), "utf8");

/** Hue in degrees, 0 to 360. */
function hue(hex: string): number {
  const [r, g, b] = [1, 3, 5].map((i) => Number.parseInt(hex.slice(i, i + 2), 16) / 255) as [
    number,
    number,
    number,
  ];
  const max = Math.max(r, g, b);
  const delta = max - Math.min(r, g, b);
  if (delta === 0) return 0;
  const sector =
    max === r ? ((g - b) / delta) % 6 : max === g ? (b - r) / delta + 2 : (r - g) / delta + 4;
  return (sector * 60 + 360) % 360;
}

/** Within 18 degrees of pure red either way round the colour wheel. */
function isRed(hex: string): boolean {
  const h = hue(hex);
  return Math.min(h, 360 - h) < 18;
}

describe("participant colours", () => {
  test("each theme has eight distinct colours and none of them is red", () => {
    for (const palette of [PARTICIPANT_COLORS.light, PARTICIPANT_COLORS.dark]) {
      expect(new Set(palette).size).toBe(8);
      expect(palette.some(isRed)).toBe(false);
    }
  });

  test("the text on every colour is readable", () => {
    for (const palette of [PARTICIPANT_COLORS.light, PARTICIPANT_COLORS.dark]) {
      for (const color of palette) {
        const ratio = contrastRatio(color, readableOn(color));
        expect(ratio, color).toBeGreaterThanOrEqual(4.5);
      }
    }
  });

  test("the stylesheet defines the same colours and text colours", () => {
    const block = (selector: string) => {
      const start = stylesheet.indexOf(selector);
      return stylesheet.slice(start, stylesheet.indexOf("\n}", start));
    };
    const themes = [
      [":root {", PARTICIPANT_COLORS.light],
      [':root[data-theme="dark"] {', PARTICIPANT_COLORS.dark],
    ] as const;
    for (const [selector, palette] of themes) {
      const css = block(selector);
      palette.forEach((color, slot) => {
        expect(css).toContain(`--c-p${slot}: ${color};`);
        expect(css).toContain(`--c-p${slot}-fg: ${readableOn(color)};`);
      });
    }
  });

  test("colour indexes wrap around after eight people", () => {
    expect(paletteSlot(0)).toBe(0);
    expect(paletteSlot(7)).toBe(7);
    expect(paletteSlot(8)).toBe(0);
    expect(paletteSlot(11)).toBe(3);
    expect(paletteSlot(-1)).toBe(7);
    expect(participantStyle(9)).toEqual({ "--p": "var(--c-p1)", "--p-fg": "var(--c-p1-fg)" });
  });
});

describe("the person at the computer", () => {
  test("is slate in both themes, readable, and not one of the eight", () => {
    for (const [theme, color] of Object.entries(LOCAL_COLORS)) {
      expect(contrastRatio(color, readableOn(color)), theme).toBeGreaterThanOrEqual(4.5);
      expect([...PARTICIPANT_COLORS.light, ...PARTICIPANT_COLORS.dark]).not.toContain(color);
    }
  });

  test("the stylesheet defines the slate and its text colour", () => {
    const light = stylesheet.slice(stylesheet.indexOf(":root {"), stylesheet.indexOf("\n}"));
    const dark = stylesheet.slice(stylesheet.indexOf(':root[data-theme="dark"] {'));
    expect(light).toContain(`--c-pl: ${LOCAL_COLORS.light};`);
    expect(light).toContain(`--c-pl-fg: ${readableOn(LOCAL_COLORS.light)};`);
    expect(dark).toContain(`--c-pl: ${LOCAL_COLORS.dark};`);
    expect(dark).toContain(`--c-pl-fg: ${readableOn(LOCAL_COLORS.dark)};`);
  });

  test("gets the slate whatever colour index the computer reports", () => {
    expect(identityStyle({ kind: "local", colorIndex: 3 })).toEqual({
      "--p": "var(--c-pl)",
      "--p-fg": "var(--c-pl-fg)",
    });
    expect(identityStyle({ kind: "remote", colorIndex: 3 })).toEqual({
      "--p": "var(--c-p3)",
      "--p-fg": "var(--c-p3-fg)",
    });
  });
});
