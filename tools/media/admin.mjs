import { readFileSync } from "node:fs";
import { mkdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { chromium } from "playwright";

const config = JSON.parse(readFileSync(0, "utf8"));
const { origin, locale, themes, username, password, output, epoch, devices } = config;
const font = await readFile(config.font);
const browser = await chromium.launch({ headless: true });
try {
  for (const theme of themes) {
    const context = await browser.newContext({
      locale: locale === "zh" ? "zh-CN" : "en-US",
      colorScheme: theme,
      timezoneId: "UTC",
      reducedMotion: "reduce",
      serviceWorkers: "block",
      viewport: { width: 1440, height: 900 },
      deviceScaleFactor: 1,
    });
    try {
      await context.route("**/*", (route) => {
        const url = new URL(route.request().url());
        if (url.origin !== origin) return route.abort();
        if (url.pathname === "/media-font") {
          return route.fulfill({ body: font, contentType: "application/octet-stream" });
        }
        return route.continue();
      });
      await context.addInitScript(({ locale, theme }) => {
        localStorage.setItem("kd.admin.locale", locale);
        localStorage.setItem("kd.admin.theme", theme);
      }, { locale, theme });

      const page = await context.newPage();
      await page.clock.setFixedTime(new Date(epoch + 2 * 60 * 60_000));
      await page.goto(`${origin}/admin/login`);
      await page.locator('input[name="username"]').fill(username);
      await page.locator('input[name="password"]').fill(password);
      await page.locator('button[type="submit"]').click();
      await page.waitForURL((url) => !url.pathname.endsWith("/login"));

      const folder = join(output, `${locale}-${theme}`);
      await mkdir(folder, { recursive: true });
      for (const [name, search, expected] of [
        ["devices", "", devices],
        ["sessions", "?tab=history", devices.filter(({ platform }) =>
          ["macos", "windows"].includes(platform)
        )],
      ]) {
        await page.goto(`${origin}/admin/${name}${search}`);
        const table = page.getByRole("table");
        for (const device of expected) {
          await table.getByText(device[locale], { exact: true }).first().waitFor();
        }
        const language = locale === "zh" ? "zh-CN" : "en";
        const html = page.locator("html");
        if (await html.getAttribute("lang") !== language ||
            await html.getAttribute("data-theme") !== theme) {
          throw new Error(`Console did not apply ${locale}-${theme}.`);
        }
        await page.addStyleTag({ content: `
          @font-face { font-family: MediaDemo; src: url("/media-font"); font-display: block; }
          :root, body, .font-mono { font-family: MediaDemo, sans-serif !important; }
        ` });
        await page.evaluate(async () => {
          const faces = await document.fonts.load("16px MediaDemo", "林悦 Mia Chen");
          if (!faces.length) throw new Error("The console could not load KD_MEDIA_FONT.");
          await document.fonts.ready;
        });
        await page.screenshot({ path: join(folder, `${name}.png`), animations: "disabled" });
      }
      await page.goto(`${origin}/admin/audit`);
      await page.getByRole("table").getByText(
        locale === "zh" ? "会话开始" : "Session started", { exact: true },
      ).first().waitFor();
    } finally {
      await context.close();
    }
  }
} finally {
  await browser.close();
}
