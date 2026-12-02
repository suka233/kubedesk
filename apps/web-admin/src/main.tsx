import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./app/app";
import { createApp } from "./app/create-app";
import "./styles.css";

async function start() {
  // Enable the development mock only when explicitly requested.
  if (import.meta.env.DEV && import.meta.env.VITE_API_MOCK === "1") {
    const { startMock } = await import("./mocks/browser");
    await startMock();
  }

  const root = document.getElementById("root");
  if (!root) throw new Error("Missing #root element");
  createRoot(root).render(
    <StrictMode>
      <App services={createApp()} />
    </StrictMode>,
  );
}

void start();
