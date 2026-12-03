import { readFile } from "node:fs/promises";
import { chromium } from "playwright";

const [source, output, width, height] = process.argv.slice(2);
const browser = await chromium.launch({ headless: true });
try {
  const page = await browser.newPage({
    viewport: { width: Number(width), height: Number(height) },
    deviceScaleFactor: 1,
  });
  await page.route("**/*", (route) => route.abort());
  const svg = (await readFile(source)).toString("base64");
  await page.setContent(
    '<body style="margin:0"><img style="display:block;width:100%;height:100vh" ' +
      `src="data:image/svg+xml;base64,${svg}"></body>`,
  );
  await page.locator("img").evaluate((image) => image.decode());
  await page.screenshot({ path: output, omitBackground: true });
} finally {
  await browser.close();
}
