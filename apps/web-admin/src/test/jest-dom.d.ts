import type { TestingLibraryMatchers } from "@testing-library/jest-dom/matchers";

// Local typings for the DOM matchers: the package's own Vitest entry declares
// `Assertion<T>`, which no longer matches Vitest 5's `Assertion<R, T>`.
declare module "vitest" {
  interface Assertion<R extends void | Promise<void> = void, T = unknown>
    extends TestingLibraryMatchers<unknown, T> {}
  interface AsymmetricMatchersContaining extends TestingLibraryMatchers<unknown, unknown> {}
}
