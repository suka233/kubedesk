import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { renderApp } from "../test/render";
import { BrandMark } from "./shell";

const FAVICON = "/admin/favicon.svg";
const icon = readFileSync(resolve(import.meta.dirname, "../../public/favicon.svg"), "utf8");

describe("BrandMark", () => {
  // Vitest serves from "/"; production builds serve from the base path set in vite.config.ts.
  beforeEach(() => vi.stubEnv("BASE_URL", "/admin/"));
  afterEach(() => vi.unstubAllEnvs());

  test("shows the generated favicon, addressed through the base path", () => {
    const { container } = render(<BrandMark />);
    const img = container.querySelector("img");
    expect(img).toHaveAttribute("src", FAVICON);
    expect(img).toHaveAttribute("alt", "");
    expect(img).toHaveAttribute("aria-hidden", "true");
    expect(img).toHaveClass("size-8");
  });

  test("takes its size from the caller", () => {
    const { container } = render(<BrandMark className="size-12" />);
    expect(container.querySelector("img")).toHaveClass("size-12");
  });

  test("the file it points at is the pixel icon: a 16-cell grid on a gradient plate", () => {
    expect(icon).toContain('viewBox="0 0 16 16"');
    expect(icon).toContain('shape-rendering="crispEdges"');
    expect(icon).toContain("<linearGradient");
    expect(icon).not.toContain("<text");
  });

  test("the sign-in page shows it instead of a letter", async () => {
    const { container } = renderApp("/login");
    await screen.findByLabelText("Username");
    const marks = container.querySelectorAll(`img[src="${FAVICON}"]`);
    expect(marks.length).toBeGreaterThan(0);
  });

  test("the sidebar shows it next to the product name", async () => {
    const { container } = renderApp("/", { signedInAs: "admin" });
    await screen.findByRole("heading", { name: "Overview" });
    expect(container.querySelector(`img[src="${FAVICON}"]`)).not.toBeNull();
  });
});
