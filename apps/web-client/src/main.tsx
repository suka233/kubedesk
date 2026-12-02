import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { App } from "./app/app";
import { createServices } from "./app/services";
import "./styles.css";

const root = document.getElementById("root");
if (!root) throw new Error("Missing #root element");

// Development only: `?preview=<scene>` shows the live session with scripted data. The check is
// a build-time constant, so production bundles carry neither the page nor its fake session.
const preview = import.meta.env.DEV ? new URLSearchParams(location.search) : null;
const scene = preview?.get("preview");
if (preview && scene) {
  void import("./preview/collaboration-preview").then((page) =>
    page.mountPreview(root, scene, preview),
  );
} else {
  createRoot(root).render(
    <StrictMode>
      <App services={createServices()} />
    </StrictMode>,
  );
}
