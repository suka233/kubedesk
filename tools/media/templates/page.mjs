// Helpers for the composite scenes: find the inputs of a generated batch, lay
// framed screenshots out on one HTML page and capture it with headless Chromium.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright";

const here = dirname(fileURLToPath(import.meta.url));
const generated = resolve(here, "..", "..", "..", "target", "media");

/** The scene settings that the build passes in the environment. */
export function sceneEnvironment() {
  const { KD_MEDIA_DIR, KD_MEDIA_SCENE, KD_MEDIA_LOCALE } = process.env;
  if (!KD_MEDIA_DIR || !KD_MEDIA_SCENE) {
    throw new Error("Run this script through build.py, which sets KD_MEDIA_DIR and KD_MEDIA_SCENE.");
  }
  return {
    output: join(KD_MEDIA_DIR, KD_MEDIA_SCENE),
    locale: KD_MEDIA_LOCALE === "en" ? "en" : "zh",
    roots: [process.env.KD_MEDIA_ASSETS, generated].filter(Boolean),
  };
}

/** Returns the first existing copy of a generated file, from this batch or from target/media. */
export function findInput(roots, relative) {
  for (const root of roots) {
    const path = join(root, relative);
    if (existsSync(path)) return path;
  }
  throw new Error(`Missing ${relative}. Build the scene that produces it first.`);
}

export const dataUrl = (path, type) => `data:${type};base64,${readFileSync(path).toString("base64")}`;

/** Reads a frame template: its image as a data URL, its pixel size and its screen rectangle. */
export function loadFrame(templatePath) {
  const { image, screen } = JSON.parse(readFileSync(templatePath, "utf8"));
  const imagePath = join(dirname(templatePath), image);
  const svg = readFileSync(imagePath, "utf8");
  const size = /<svg[^>]*\swidth="(\d+)"[^>]*\sheight="(\d+)"/.exec(svg);
  if (!size) throw new Error(`Set integer width and height on the root of ${image}.`);
  return { url: dataUrl(imagePath, "image/svg+xml"), width: Number(size[1]), height: Number(size[2]), screen };
}

/**
 * One framed screenshot. The frame is scaled by `scale` and placed so that its screen
 * opening starts at `at`; the screenshot fills the opening under the frame.
 */
export function framed(frame, screenshotUrl, { at, scale, z }) {
  const { screen } = frame;
  const box = (value) => `${(value * scale).toFixed(3)}px`;
  const left = at.x - screen.x * scale;
  const top = at.y - screen.y * scale;
  return `<div style="position:absolute;z-index:${z};left:${left.toFixed(3)}px;top:${top.toFixed(3)}px;width:${box(frame.width)};height:${box(frame.height)}">
  <img src="${screenshotUrl}" style="position:absolute;left:${box(screen.x)};top:${box(screen.y)};width:${box(screen.width)};height:${box(screen.height)};object-fit:cover">
  <img src="${frame.url}" style="position:absolute;left:0;top:0;width:100%;height:100%">
</div>`;
}

/** Captures a page without network access and writes it as a one-frame sequence. */
export async function writeFrame({ html, width, height, directory }) {
  mkdirSync(directory, { recursive: true });
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 });
    await page.route("**/*", (route) => route.abort());
    await page.setContent(
      `<body style="margin:0;width:${width}px;height:${height}px;position:relative;overflow:hidden;background:#e8ecf6">${html}</body>`,
    );
    await page.evaluate(() =>
      Promise.all([...document.images].map((image) => image.decode())),
    );
    await page.screenshot({ path: join(directory, "frame-000000.png") });
  } finally {
    await browser.close();
  }
  writeFileSync(join(directory, "frames.json"), JSON.stringify({ fps: 1, frames: 1, poster: 0 }) + "\n");
}

/** The backdrop of the framed templates, for pages made of several parts. */
export const BACKDROP =
  "position:absolute;inset:0;background:radial-gradient(70% 70% at 28% 18%,rgba(255,255,255,.6),rgba(255,255,255,0)),linear-gradient(135deg,#eef1f8,#e2e8f5)";

export const templates = join(here);
