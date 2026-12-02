import { describe, expect, test } from "vitest";
import { dictionaries, translate } from "./index";

const placeholders = (text: string) => [...text.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();

describe("dictionaries", () => {
  test("English and Chinese define the same keys", () => {
    expect(Object.keys(dictionaries.zh).sort()).toEqual(Object.keys(dictionaries.en).sort());
  });

  test("both languages use the same placeholders", () => {
    for (const key of Object.keys(dictionaries.en) as Array<keyof typeof dictionaries.en>) {
      expect(placeholders(dictionaries.zh[key]), key).toEqual(placeholders(dictionaries.en[key]));
    }
  });

  test("every failure kind has a title and a body in both languages", () => {
    const kinds = Object.keys(dictionaries.en)
      .filter((key) => key.endsWith(".title") && key.startsWith("failure."))
      .map((key) => key.split(".")[1]);
    expect(kinds.length).toBeGreaterThan(15);
    for (const kind of kinds) {
      expect(dictionaries.en).toHaveProperty(`failure.${kind}.body`);
      expect(dictionaries.zh).toHaveProperty(`failure.${kind}.body`);
    }
  });

  test("placeholders are filled in", () => {
    expect(translate("en", "failure.deviceOffline.body", { id: "a1234" })).toContain("a1234");
  });
});
