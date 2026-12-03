import { readFile, rename, writeFile } from "node:fs/promises";
import { setTimeout as delay } from "node:timers/promises";
import { join } from "node:path";
import { chromium } from "playwright";

const config = JSON.parse(await readFile(process.argv[2], "utf8"));
const { work, origin, width, height, locale, theme, device, id, password } = config;
const zh = locale === "zh";

async function desktopEvent(name, accept = () => true) {
  const file = join(work, `${name}.json`);
  const deadline = Date.now() + 5000;
  while (Date.now() < deadline) {
    try {
      const event = JSON.parse(await readFile(file, "utf8"));
      if (accept(event)) return event;
    } catch (error) {
      if (error.code !== "ENOENT") throw error;
    }
    await delay(25);
  }
  throw new Error(`The desktop did not report ${name}.`);
}

async function armMarkers(page) {
  const timing = { ...config.timing, start: Date.now() + 1200 };
  await writeFile(join(work, "sync.tmp"), JSON.stringify(timing));
  await rename(join(work, "sync.tmp"), join(work, "sync.json"));
  await page.evaluate(({ start, offsets, pulse }) => {
    const marker = document.createElement("div");
    Object.assign(marker.style, {
      position: "fixed", right: "0", bottom: "0", width: "32px", height: "32px",
      pointerEvents: "none", zIndex: "2147483647",
    });
    document.body.append(marker);
    const timer = setInterval(() => {
      const now = Date.now() - start;
      marker.style.backgroundColor = offsets.some((at) => at <= now && now < at + pulse)
        ? "#ff00ff" : "black";
      if (now >= offsets.at(-1) + pulse) clearInterval(timer);
    }, 8);
  }, timing);
  return timing.start;
}

async function showPointer(page) {
  await page.evaluate(() => {
    const pointer = document.createElement("div");
    Object.assign(pointer.style, {
      position: "fixed", left: "0", top: "0", width: "23px", height: "23px", opacity: "0",
      border: "2px solid white", borderRadius: "50%", boxShadow: "0 0 0 1px #186bd4",
      pointerEvents: "none", zIndex: "2147483646",
    });
    document.body.append(pointer);
    const place = (event) => {
      pointer.style.opacity = "1";
      pointer.style.transform = `translate(${event.clientX - 11.5}px, ${event.clientY - 11.5}px)`;
    };
    window.addEventListener("pointermove", place, true);
    window.addEventListener("pointerdown", (event) => {
      place(event);
      pointer.style.backgroundColor = "#418fffcc";
      window.setTimeout(() => { pointer.style.backgroundColor = "transparent"; }, 240);
    }, true);
  });
}

async function capture(page) {
  const diagnostics = [];
  page.on("pageerror", (error) => diagnostics.push(error.message));
  page.on("console", (message) => {
    if (message.type() === "error") diagnostics.push(message.text());
  });
  const response = await page.goto(`${origin}/web/`);
  if (!response?.ok()) throw new Error(`The server could not serve /web/ (${response?.status()}).`);
  await page.evaluate(() => document.fonts.ready);
  const field = page.locator('input[name="device"]');
  await field.waitFor();
  await showPointer(page);
  const start = await armMarkers(page);
  const cut = start + config.lead;
  const until = (offset) => delay(Math.max(0, cut + offset - Date.now()));

  try {
    await until(550);
    await field.pressSequentially(id, { delay: 55 });
    await page.locator('input[name="device-password"]').fill(password);
    await until(1750);
    await page.locator('button[type="submit"]').click();
    const verify = page.getByRole("dialog");
    await verify.waitFor({ timeout: 8500 });
    const hostLog = await readFile(join(work, "host.log"), "utf8");
    const fingerprint = hostLog.match(/Hosting ID=\S+ fingerprint=(\S+)/)?.[1];
    const dialog = await verify.innerText();
    if (!fingerprint || !dialog.includes(fingerprint) || !dialog.includes(device)) {
      throw new Error("The verification dialog did not match the controlled device identity.");
    }
    await delay(700);
    await verify.getByRole("button", { name: zh ? "验证码一致" : "The codes match" }).click();

    const canvas = page.locator("canvas[aria-label]");
    await canvas.waitFor({ timeout: 6000 });
    await page.waitForFunction(() => {
      const canvas = document.querySelector("canvas[aria-label]");
      const pixel = canvas?.getContext("2d")?.getImageData(canvas.width * .16, canvas.height * .53, 1, 1).data;
      return pixel && pixel[0] > 190 && pixel[1] > 190 && pixel[2] > 190;
    }, undefined, { timeout: 6000 });

    await page.evaluate(() => {
      window.liveSamples = [];
      window.setInterval(() => {
        for (const button of document.querySelectorAll("button")) {
          const match = button.textContent.match(/([\d.]+) ms\s*·\s*(\d+) (?:fps|帧\/秒)/);
          if (match) {
            window.liveSamples.push({ at: Date.now(), rttMs: Number(match[1]), fps: Number(match[2]) });
            break;
          }
        }
      }, 450);
    });

    const box = await canvas.boundingBox();
    const scale = Math.min(box.width / width, box.height / height);
    const point = ({ x, y }) => ({
      x: box.x + (box.width - width * scale) / 2 + x * scale,
      y: box.y + (box.height - height * scale) / 2 + y * scale,
    });
    let cursor = point({ x: 178, y: 564 });
    async function move(target, steps, interval) {
      for (let step = 1; step <= steps; step += 1) {
        await page.mouse.move(cursor.x + (target.x - cursor.x) * step / steps,
          cursor.y + (target.y - cursor.y) * step / steps);
        await delay(interval);
      }
      cursor = target;
    }

    await until(5600);
    if (Date.now() > cut + 8000) throw new Error("The connection took too long for the recording.");
    await page.mouse.move(cursor.x, cursor.y);
    const open = point(await desktopEvent("desktop-ready"));
    await move(open, 28, 34);
    await delay(350);
    await page.evaluate(() => {
      window.liveClick = null;
      window.addEventListener("pointerup", () => { window.liveClick = Date.now(); }, { once: true });
    });
    await page.mouse.click(open.x, open.y);
    const opened = await desktopEvent("notes-open");
    const click = await page.evaluate(() => window.liveClick);
    if (click === null || opened.at < click) throw new Error("Could not time the remote click.");
    const notes = await desktopEvent("notes-window");

    await until(9500);
    const edit = point({ x: notes.x + 105, y: notes.y + 126 });
    await move(edit, 15, 26);
    await page.mouse.click(edit.x, edit.y);
    const message = "checks passed";
    await page.keyboard.type(message, { delay: 150 });
    const typed = await desktopEvent("notes-text", (event) => event.text === message);

    await until(13700);
    const title = point({ x: notes.x + 170, y: notes.y - 10 });
    await move(title, 16, 24);
    await page.mouse.down();
    await move(point({ x: notes.x + 388, y: notes.y + 210 }), 45, 30);
    await page.mouse.up();
    const moved = await desktopEvent("notes-window", (event) => event.x - notes.x >= 180 && event.y - notes.y >= 180);
    if (Date.now() >= cut + config.duration) throw new Error("The drag finished after the recording.");
    await until(config.duration);
    await canvas.waitFor({ timeout: 1000 });
    const samples = await page.evaluate(() => window.liveSamples);
    if (!samples.some((sample) => sample.fps > 0)) throw new Error("The session had no live statistics.");
    console.log(JSON.stringify({
      locale, clickToX11Ms: opened.at - click, dragPixels: [moved.x - notes.x, moved.y - notes.y],
      openSeconds: (opened.at - cut) / 1000, typedSeconds: (typed.at - cut) / 1000,
      dragSeconds: (moved.at - cut) / 1000,
      samples: samples.map(({ at, ...sample }) => ({ ...sample, seconds: (at - cut) / 1000 })),
    }));
    await delay(Math.max(0, start + config.timing.offsets.at(-1) + config.timing.pulse + 350 - Date.now()));
  } catch (error) {
    console.error(diagnostics.join("\n"));
    console.error((await page.locator("body").innerText()).slice(0, 700));
    throw error;
  }
}

const browser = await chromium.launch({ headless: true, executablePath: "/usr/bin/chromium-headless-shell" });
try {
  const context = await browser.newContext({
    locale: zh ? "zh-CN" : "en-US", colorScheme: theme, deviceScaleFactor: 1,
    serviceWorkers: "block", viewport: { width, height }, recordVideo: { dir: join(work, "video"), size: { width, height } },
  });
  try {
    await context.addInitScript(({ locale, theme }) => {
      localStorage.setItem("kd.web.locale", locale);
      localStorage.setItem("kd.web.theme", theme);
    }, { locale, theme });
    const page = await context.newPage();
    await capture(page);
    const video = page.video();
    await context.close();
    await video.saveAs(join(work, "controller.webm"));
  } finally {
    await context.close();
  }
} finally {
  await browser.close();
}
