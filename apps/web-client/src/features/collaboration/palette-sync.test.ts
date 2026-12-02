import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, test } from "vitest";
import { LOCAL_COLORS, PARTICIPANT_COLORS } from "./colors";

// The shared Flutter package owns the participant colours; the web client keeps copies in
// `colors.ts` and `styles.css`. These tests fail as soon as a copy drifts from the package.
const shared = readFileSync(
  resolve(
    import.meta.dirname,
    "../../../../../flutter_packages/kd_ui/lib/src/participant_palette.dart",
  ),
  "utf8",
);
const stylesheet = readFileSync(resolve(import.meta.dirname, "../../styles.css"), "utf8");

/** `#rrggbb` in lower case for every `Color(0xFFRRGGBB)` in `source`, in order. */
const colorsIn = (source: string): string[] =>
  [...source.matchAll(/Color\(0xFF([0-9A-Fa-f]{6})\)/g)].map(([, hex]) => `#${hex}`.toLowerCase());

function sharedSet(name: "light" | "dark"): string[] {
  const list = shared.match(new RegExp(`static const List<Color> ${name} = \\[([^\\]]*)\\]`));
  return colorsIn(list?.[1] ?? "");
}

function sharedLocal(name: "localLight" | "localDark"): string[] {
  return colorsIn(shared.match(new RegExp(`static const Color ${name} = [^;]*;`))?.[0] ?? "");
}

/** The declarations of the light theme (the first `:root` block) or of the dark one. */
function theme(name: "light" | "dark"): string {
  const block =
    name === "light"
      ? stylesheet.match(/:root\s*\{([^}]*)\}/)
      : stylesheet.match(/:root\[data-theme="dark"\]\s*\{([^}]*)\}/);
  return block?.[1] ?? "";
}

/** The `#rrggbb` value of the custom property `--name` in `declarations`, in lower case. */
function property(declarations: string, name: string): string | undefined {
  return declarations.match(new RegExp(`${name}:\\s*(#[0-9a-fA-F]{6})\\s*;`))?.[1]?.toLowerCase();
}

describe("the shared palette", () => {
  test("the parts of the Dart file the comparison reads are found", () => {
    // Without this, a changed layout of the Dart file would make every comparison below vacuous.
    expect(sharedSet("light")).toHaveLength(8);
    expect(sharedSet("dark")).toHaveLength(8);
    expect(sharedLocal("localLight")).toHaveLength(1);
    expect(sharedLocal("localDark")).toHaveLength(1);
    expect(theme("light")).toContain("--c-p0:");
    expect(theme("dark")).toContain("--c-p0:");
  });

  test("colors.ts has the same eight colours in each theme", () => {
    expect(PARTICIPANT_COLORS.light.map((color) => color.toLowerCase())).toEqual(
      sharedSet("light"),
    );
    expect(PARTICIPANT_COLORS.dark.map((color) => color.toLowerCase())).toEqual(sharedSet("dark"));
  });

  test("colors.ts has the same colour for the person at the computer", () => {
    expect([LOCAL_COLORS.light.toLowerCase()]).toEqual(sharedLocal("localLight"));
    expect([LOCAL_COLORS.dark.toLowerCase()]).toEqual(sharedLocal("localDark"));
  });

  test.each(["light", "dark"] as const)(
    "styles.css has the same colours in the %s theme",
    (name) => {
      const declarations = theme(name);
      const slots = Array.from({ length: 8 }, (_, slot) => property(declarations, `--c-p${slot}`));
      expect(slots).toEqual(sharedSet(name));
      expect([property(declarations, "--c-pl")]).toEqual(
        sharedLocal(name === "light" ? "localLight" : "localDark"),
      );
    },
  );
});
