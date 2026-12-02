import { cleanup, configure } from "@testing-library/react";
import { afterAll, afterEach, beforeAll } from "vitest";
import { resetDb } from "../mocks/db";
import { setMockLatency } from "../mocks/handlers";
import { server } from "../mocks/node";

// The package's own Vitest typings clash with Vitest 5's `Assertion`; see jest-dom.d.ts.
// Importing through a variable keeps TypeScript from loading them.
const jestDom = "@testing-library/jest-dom/vitest";
await import(/* @vite-ignore */ jestDom);

// The first render pulls in the router and every page, which is slow on a busy machine.
configure({ asyncUtilTimeout: 5000 });

beforeAll(() => {
  setMockLatency(0);
  server.listen({ onUnhandledFrame: "error" });
});

afterEach(() => {
  cleanup();
  server.resetHandlers();
  resetDb();
  localStorage.clear();
});

afterAll(() => server.close());
