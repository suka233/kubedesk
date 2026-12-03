// Composite scene: the admin console device list inside a generic browser window.
// Reads the generated screenshot and writes one frame to KD_MEDIA_DIR/KD_MEDIA_SCENE.
import { join } from "node:path";
import {
  dataUrl, findInput, framed, loadFrame, sceneEnvironment, templates, writeFrame,
} from "../templates/page.mjs";

const { output, locale, roots } = sceneEnvironment();
const frame = loadFrame(join(templates, "browser.json"));
const screenshot = dataUrl(findInput(roots, `admin/${locale}-light/devices.png`), "image/png");

const html = [
  // The framed template carries its own backdrop and fills the canvas.
  framed(frame, screenshot, { at: { x: frame.screen.x, y: frame.screen.y }, scale: 1, z: 1 }),
].join("\n");

await writeFrame({ html, width: frame.width, height: frame.height, directory: output });
