// Composite scene: the desktop app, the web client and the phone app side by side,
// each inside a generic device frame. Reads three generated screenshots and writes
// one frame to KD_MEDIA_DIR/KD_MEDIA_SCENE for the build to encode.
import { join } from "node:path";
import {
  BACKDROP, dataUrl, findInput, framed, loadFrame, sceneEnvironment, templates, writeFrame,
} from "../templates/page.mjs";

const { output, locale, roots } = sceneEnvironment();
const input = (relative) => dataUrl(findInput(roots, relative), "image/png");

const browser = loadFrame(join(templates, "parts", "browser-device.json"));
const laptop = loadFrame(join(templates, "parts", "laptop-device.json"));
const phone = loadFrame(join(templates, "parts", "phone-device.json"));

// Back to front: the web client, the desktop app, the phone app. Each placement
// gives the top left of the screen and the scale of the whole device.
const html = [
  `<div style="${BACKDROP}"></div>`,
  framed(browser, input(`web-connect/${locale}-light/connect.png`), { at: { x: 816, y: 84 }, scale: 0.56, z: 1 }),
  framed(laptop, input(`platform-desktop/${locale}-light/session.png`), { at: { x: 70, y: 418 }, scale: 0.64, z: 2 }),
  framed(phone, input(`mobile-home/${locale}-light/home.png`), { at: { x: 948, y: 335 }, scale: 0.7, z: 3 }),
].join("\n");

await writeFrame({ html, width: 1600, height: 1000, directory: output });
