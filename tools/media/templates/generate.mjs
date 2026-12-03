// Writes the device frame templates in this directory: a laptop, a phone and a
// browser window, each as an SVG with a transparent screen opening plus the JSON
// that records the opening rectangle (the format used by compose.py).
//
//   node tools/media/templates/generate.mjs
//
// The framed templates have an opaque backdrop and fill the whole canvas of the
// scene that uses them. The device-only variants in parts/ have a transparent
// surround and are placed by the composite scenes. Both come from the same
// drawing code, so the geometry stays in one place. The drawings are generic and
// contain no text, fonts or raster images.
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));

const n = (value) => Number(value.toFixed(2));

/** Rounded rectangle path. `r` is one radius or [topLeft, topRight, bottomRight, bottomLeft]. */
function rounded(x, y, w, h, r) {
  const [tl, tr, br, bl] = Array.isArray(r) ? r : [r, r, r, r];
  const arc = (radius, dx, dy) => (radius ? `A${n(radius)} ${n(radius)} 0 0 1 ${n(dx)} ${n(dy)}` : "");
  return [
    `M${n(x + tl)} ${n(y)}`,
    `H${n(x + w - tr)}`, arc(tr, x + w, y + tr),
    `V${n(y + h - br)}`, arc(br, x + w - br, y + h),
    `H${n(x + bl)}`, arc(bl, x, y + h - bl),
    `V${n(y + tl)}`, arc(tl, x + tl, y),
    "Z",
  ].join("");
}

const BACKDROP = `
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#eef1f8"/>
      <stop offset="1" stop-color="#e2e8f5"/>
    </linearGradient>
    <radialGradient id="glow" cx="0.28" cy="0.18" r="0.7">
      <stop offset="0" stop-color="#ffffff" stop-opacity="0.6"/>
      <stop offset="1" stop-color="#ffffff" stop-opacity="0"/>
    </radialGradient>`;

const blur = (id, deviation, width, height) =>
  `<filter id="${id}" filterUnits="userSpaceOnUse" x="-100" y="-100" width="${width + 200}" height="${height + 200}">` +
  `<feGaussianBlur stdDeviation="${deviation}"/></filter>`;

/** Wraps the device drawing. The screen opening is cut out of everything with a mask. */
function document({ width, height, backdrop, defs, body, hole }) {
  const fill = backdrop
    ? `<rect width="${width}" height="${height}" fill="url(#bg)"/><rect width="${width}" height="${height}" fill="url(#glow)"/>`
    : "";
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}">
  <defs>${backdrop ? BACKDROP : ""}
    ${blur("far", 26, width, height)}
    ${blur("near", 6, width, height)}${defs}
    <mask id="cut" maskUnits="userSpaceOnUse" x="0" y="0" width="${width}" height="${height}">
      <rect width="${width}" height="${height}" fill="#fff"/>
      <path d="${hole}" fill="#000"/>
    </mask>
  </defs>
  <g mask="url(#cut)">
    ${fill}
${body}
  </g>
</svg>
`;
}

const SHADOW = "#1c2a55";

function laptop({ width, height, openW, openH, backdrop }) {
  const k = openW / 1280;
  const side = Math.round(16 * k);
  const top = Math.round(26 * k);
  const bottom = Math.round(22 * k);
  const lidW = openW + 2 * side;
  const lidH = openH + top + bottom;
  const baseH = Math.round(26 * k);
  const overhang = Math.round(36 * k);
  const baseW = lidW + 2 * overhang;
  const totalH = lidH + baseH;
  let x0;
  let y0;
  if (backdrop) {
    x0 = (width - lidW) / 2;
    y0 = Math.round((height - totalH) / 2 - 14 * k);
  } else {
    width = baseW + 160;
    height = totalH + 140;
    x0 = (width - lidW) / 2;
    y0 = 40;
  }
  const cx = x0 + lidW / 2;
  const ox = x0 + side;
  const oy = y0 + top;
  const baseX = cx - baseW / 2;
  const baseY = y0 + lidH;
  const lid = rounded(x0, y0, lidW, lidH, [20 * k, 20 * k, 8 * k, 8 * k]);
  const base = rounded(baseX, baseY, baseW, baseH, [3 * k, 3 * k, 16 * k, 16 * k]);
  const hole = rounded(ox, oy, openW, openH, 8 * k);
  const notchW = 170 * k;
  const notchD = 7 * k;
  const defs = `
    <linearGradient id="lid" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#2a2f3b"/><stop offset="1" stop-color="#171b22"/>
    </linearGradient>
    <linearGradient id="base" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#dfe3ec"/><stop offset="0.55" stop-color="#c3c9d6"/><stop offset="1" stop-color="#a5adbd"/>
    </linearGradient>
    <linearGradient id="hinge" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#000" stop-opacity="0.34"/><stop offset="1" stop-color="#000" stop-opacity="0"/>
    </linearGradient>
    <clipPath id="baseClip"><path d="${base}"/></clipPath>`;
  const body = `    <g opacity="0.3" filter="url(#far)" transform="translate(0 ${n(26 * k)})" fill="${SHADOW}">
      <path d="${lid}"/><path d="${base}"/>
    </g>
    <ellipse cx="${n(cx)}" cy="${n(baseY + baseH + 2 * k)}" rx="${n(baseW * 0.47)}" ry="${n(7 * k)}" fill="${SHADOW}" opacity="0.4" filter="url(#near)"/>
    <path d="${base}" fill="url(#base)"/>
    <g clip-path="url(#baseClip)">
      <rect x="${n(baseX)}" y="${n(baseY)}" width="${n(baseW)}" height="${n(7 * k)}" fill="url(#hinge)"/>
      <rect x="${n(baseX)}" y="${n(baseY + baseH - 3 * k)}" width="${n(baseW)}" height="${n(3 * k)}" fill="#8f97a9" opacity="0.7"/>
      <path d="M${n(cx - notchW / 2)} ${n(baseY)}Q${n(cx)} ${n(baseY + 2 * notchD)} ${n(cx + notchW / 2)} ${n(baseY)}Z" fill="#7d8598" opacity="0.38"/>
    </g>
    <path d="${lid}" fill="url(#lid)"/>
    <path d="${lid}" fill="none" stroke="#fff" stroke-opacity="0.16" stroke-width="1"/>
    <path d="${hole}" fill="none" stroke="#07090c" stroke-width="${n(4 * k)}"/>
    <circle cx="${n(cx)}" cy="${n(y0 + top / 2)}" r="${n(4.6 * k)}" fill="#0c0e13"/>
    <circle cx="${n(cx)}" cy="${n(y0 + top / 2)}" r="${n(2.1 * k)}" fill="#1f2a44"/>
    <circle cx="${n(cx - 0.7 * k)}" cy="${n(y0 + top / 2 - 0.7 * k)}" r="${n(0.7 * k)}" fill="#6b7ea8" opacity="0.8"/>`;
  return {
    svg: document({ width, height, backdrop, defs, body, hole }),
    width,
    height,
    screen: { x: ox, y: oy, width: openW, height: openH },
  };
}

function phone({ width, height, openW, openH, backdrop }) {
  const k = openW / 396;
  const rim = Math.round(3 * k);
  const side = Math.round(11 * k);
  const vertical = Math.round(15 * k);
  const bodyW = openW + 2 * (side + rim);
  const bodyH = openH + 2 * (vertical + rim);
  let x0;
  let y0;
  if (backdrop) {
    x0 = (width - bodyW) / 2;
    y0 = (height - bodyH) / 2;
  } else {
    width = bodyW + 160;
    height = bodyH + 140;
    x0 = 80;
    y0 = 40;
  }
  const cx = x0 + bodyW / 2;
  const ox = x0 + rim + side;
  const oy = y0 + rim + vertical;
  const outer = rounded(x0, y0, bodyW, bodyH, 54 * k);
  const bezel = rounded(x0 + rim, y0 + rim, bodyW - 2 * rim, bodyH - 2 * rim, 51 * k);
  const hole = rounded(ox, oy, openW, openH, 40 * k);
  const button = (x, y, h) =>
    `<rect x="${n(x)}" y="${n(y)}" width="${n(3 * k)}" height="${n(h)}" rx="${n(1.5 * k)}" fill="#a4abbb"/>`;
  const defs = `
    <linearGradient id="rim" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#d9dde6"/><stop offset="0.5" stop-color="#aeb5c3"/><stop offset="1" stop-color="#8e96a8"/>
    </linearGradient>
    <linearGradient id="bezel" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#1c2029"/><stop offset="1" stop-color="#0d1015"/>
    </linearGradient>`;
  const body = `    <g opacity="0.3" filter="url(#far)" transform="translate(0 ${n(24 * k)})" fill="${SHADOW}"><path d="${outer}"/></g>
    <g opacity="0.3" filter="url(#near)" transform="translate(0 ${n(6 * k)})" fill="${SHADOW}"><path d="${outer}"/></g>
    ${button(x0 - 3 * k + 1, y0 + 190 * k, 54 * k)}
    ${button(x0 - 3 * k + 1, y0 + 258 * k, 54 * k)}
    ${button(x0 + bodyW - 1, y0 + 226 * k, 88 * k)}
    <path d="${outer}" fill="url(#rim)"/>
    <path d="${bezel}" fill="url(#bezel)"/>
    <path d="${outer}" fill="none" stroke="#fff" stroke-opacity="0.35" stroke-width="1"/>
    <path d="${hole}" fill="none" stroke="#050607" stroke-width="${n(3 * k)}"/>
    <circle cx="${n(cx)}" cy="${n(y0 + rim + vertical / 2)}" r="${n(4.4 * k)}" fill="#07080b"/>
    <circle cx="${n(cx)}" cy="${n(y0 + rim + vertical / 2)}" r="${n(2 * k)}" fill="#1f2a44"/>`;
  return {
    svg: document({ width, height, backdrop, defs, body, hole }),
    width,
    height,
    screen: { x: ox, y: oy, width: openW, height: openH },
  };
}

function browser({ width, height, openW, openH, backdrop }) {
  const tabs = 38;
  const toolbar = 46;
  const chrome = tabs + toolbar;
  const radius = 14;
  const bodyW = openW;
  const bodyH = chrome + openH;
  let x0;
  let y0;
  if (backdrop) {
    x0 = (width - bodyW) / 2;
    y0 = Math.round((height - bodyH) / 2);
  } else {
    width = bodyW + 160;
    height = bodyH + 140;
    x0 = 80;
    y0 = 40;
  }
  const oy = y0 + chrome;
  const win = rounded(x0, y0, bodyW, bodyH, radius);
  const hole = rounded(x0, oy, openW, openH, [0, 0, radius, radius]);
  const tabX = x0 + 96;
  const tab = rounded(tabX, y0 + 8, 236, tabs - 8 + 1, [10, 10, 0, 0]);
  const grey = "#8a93a7";
  const nav = (x, d) =>
    `<path d="${d}" transform="translate(${n(x)} ${n(y0 + tabs + toolbar / 2)})" fill="none" stroke="${grey}" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>`;
  const pillX = x0 + 150;
  const pillW = bodyW - 150 - 120;
  const pillY = y0 + tabs + 8;
  const rightX = x0 + bodyW;
  const defs = `
    <linearGradient id="strip" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#e3e7f0"/><stop offset="1" stop-color="#d9dee9"/>
    </linearGradient>
    <clipPath id="winClip"><path d="${win}"/></clipPath>`;
  const body = `    <g opacity="0.28" filter="url(#far)" transform="translate(0 22)" fill="${SHADOW}"><path d="${win}"/></g>
    <g opacity="0.3" filter="url(#near)" transform="translate(0 5)" fill="${SHADOW}"><path d="${win}"/></g>
    <g clip-path="url(#winClip)">
      <rect x="${n(x0)}" y="${n(y0)}" width="${n(bodyW)}" height="${n(bodyH)}" fill="#f6f7fb"/>
      <rect x="${n(x0)}" y="${n(y0)}" width="${n(bodyW)}" height="${tabs}" fill="url(#strip)"/>
      <circle cx="${n(x0 + 24)}" cy="${n(y0 + tabs / 2)}" r="6" fill="#b4bbca"/>
      <circle cx="${n(x0 + 46)}" cy="${n(y0 + tabs / 2)}" r="6" fill="#b4bbca"/>
      <circle cx="${n(x0 + 68)}" cy="${n(y0 + tabs / 2)}" r="6" fill="#b4bbca"/>
      <path d="${tab}" fill="#f6f7fb"/>
      <circle cx="${n(tabX + 22)}" cy="${n(y0 + 23)}" r="6" fill="#aab3c6"/>
      <rect x="${n(tabX + 40)}" y="${n(y0 + 20)}" width="96" height="6" rx="3" fill="#cfd5e1"/>
      <path d="M${n(tabX + 236 - 26)} ${n(y0 + 19)}l8 8m0 -8l-8 8" stroke="#a3acbf" stroke-width="1.8" stroke-linecap="round"/>
      <path d="M${n(tabX + 236 + 22)} ${n(y0 + 23)}h12m-6 -6v12" stroke="#9aa3b7" stroke-width="1.8" stroke-linecap="round"/>
      ${nav(x0 + 34, "M3 -7L-5 0L3 7")}
      ${nav(x0 + 70, "M-3 -7L5 0L-3 7")}
      ${nav(x0 + 108, "M7 -2A8 8 0 1 0 8 3M7 -8V-2H1")}
      <rect x="${n(pillX)}" y="${n(pillY)}" width="${n(pillW)}" height="30" rx="15" fill="#ffffff" stroke="#d5dae6"/>
      <rect x="${n(pillX + 18)}" y="${n(pillY + 13)}" width="10" height="8" rx="2" fill="#aab3c6"/>
      <path d="M${n(pillX + 20)} ${n(pillY + 13)}v-3a3 3 0 0 1 6 0v3" fill="none" stroke="#aab3c6" stroke-width="1.8"/>
      <circle cx="${n(rightX - 42)}" cy="${n(y0 + tabs + toolbar / 2)}" r="11" fill="#c3cad8"/>
      <circle cx="${n(rightX - 84)}" cy="${n(y0 + tabs + toolbar / 2 - 6)}" r="2" fill="${grey}"/>
      <circle cx="${n(rightX - 84)}" cy="${n(y0 + tabs + toolbar / 2)}" r="2" fill="${grey}"/>
      <circle cx="${n(rightX - 84)}" cy="${n(y0 + tabs + toolbar / 2 + 6)}" r="2" fill="${grey}"/>
      <rect x="${n(x0)}" y="${n(oy - 1)}" width="${n(bodyW)}" height="1" fill="#cfd5e2"/>
    </g>
    <path d="${win}" fill="none" stroke="#1c2a55" stroke-opacity="0.16" stroke-width="1"/>`;
  return {
    svg: document({ width, height, backdrop, defs, body, hole }),
    width,
    height,
    screen: { x: x0, y: oy, width: openW, height: openH },
  };
}

function write(directory, name, frame, image = `${name}.svg`) {
  mkdirSync(directory, { recursive: true });
  writeFileSync(join(directory, image), frame.svg);
  writeFileSync(join(directory, `${name}.json`), JSON.stringify({ image, screen: frame.screen }, null, 2) + "\n");
  console.log(`${join(directory, name)}: canvas ${frame.width}x${frame.height}, screen`, frame.screen);
}

write(here, "laptop-hero", laptop({ width: 1920, height: 1080, openW: 1344, openH: 840, backdrop: true }));
write(here, "laptop", laptop({ width: 1600, height: 1000, openW: 1280, openH: 800, backdrop: true }));
write(here, "phone", phone({ width: 1280, height: 960, openW: 396, openH: 858, backdrop: true }));
write(here, "browser", browser({ width: 1600, height: 1000, openW: 1328, openH: 830, backdrop: true }));

const parts = join(here, "parts");
write(parts, "laptop-device", laptop({ openW: 1280, openH: 800, backdrop: false }));
write(parts, "phone-device", phone({ openW: 396, openH: 858, backdrop: false }));
write(parts, "browser-device", browser({ openW: 1328, openH: 830, backdrop: false }));
