import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { loadEnv, type Plugin } from "vite";
import { defineConfig } from "vitest/config";

const BASE = "/admin/";

/** Serves the MSW worker straight from node_modules in dev, so no copy is ever shipped in `dist`. */
function mockWorker(): Plugin {
  return {
    name: "serve-mock-worker",
    apply: "serve",
    configureServer(server) {
      const file = createRequire(import.meta.url).resolve("msw/mockServiceWorker.js");
      server.middlewares.use(`${BASE}mockServiceWorker.js`, (_req, res) => {
        res.setHeader("Content-Type", "text/javascript");
        res.setHeader("Service-Worker-Allowed", BASE);
        res.end(readFileSync(file));
      });
    },
  };
}

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), "VITE_");
  const target = env.VITE_API_TARGET ?? "http://127.0.0.1:8080";
  return {
    base: BASE,
    plugins: [react(), tailwindcss(), mockWorker()],
    server: {
      proxy: { "/api": target, "/.well-known": target },
    },
    test: {
      environment: "jsdom",
      setupFiles: ["./src/test/setup.ts"],
      css: false,
      restoreMocks: true,
      testTimeout: 20_000,
    },
  };
});
