import { cleanup, configure } from "@testing-library/react";
import { afterEach } from "vitest";

// The package's own Vitest typings clash with Vitest 5's `Assertion`; see jest-dom.d.ts.
// Importing through a variable keeps TypeScript from loading them.
const jestDom = "@testing-library/jest-dom/vitest";
await import(/* @vite-ignore */ jestDom);

configure({ asyncUtilTimeout: 5000 });

afterEach(() => {
  cleanup();
  localStorage.clear();
  sessionStorage.clear();
});
