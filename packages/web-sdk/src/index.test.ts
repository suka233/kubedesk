import { expect, test } from "vitest";
import { VERSION } from "./index";

test("exports the package version", () => {
  expect(VERSION).toBe("0.1.0");
});
