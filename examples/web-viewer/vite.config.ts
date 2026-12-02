import { defineConfig } from "vite";

const target = process.env.KD_SERVER_ORIGIN ?? "http://127.0.0.1:8080";

export default defineConfig({
  base: "/web/",
  build: { outDir: "dist/web", emptyOutDir: true },
  server: {
    proxy: {
      "/.well-known/kubedesk": { target, changeOrigin: true },
      "/kd/ws": { target, changeOrigin: true, ws: true },
    },
  },
});
