import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { defineConfig } from "vitest/config";

const BASE = "/web/";
const target = process.env.KD_SERVER_ORIGIN ?? "http://127.0.0.1:8080";
const proxy = {
  "/api": { target, changeOrigin: true },
  "/.well-known/kubedesk": { target, changeOrigin: true },
  "/kd/ws": { target, changeOrigin: true, ws: true },
};

export default defineConfig({
  base: BASE,
  plugins: [react(), tailwindcss()],
  build: { target: "es2022" },
  server: { proxy },
  preview: { proxy },
  test: {
    environment: "jsdom",
    setupFiles: ["./src/test/setup.ts"],
    css: false,
    restoreMocks: true,
    testTimeout: 20_000,
  },
});
