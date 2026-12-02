import type { AnnotationPoint, AnnotationStyle } from "@kubedesk/web-sdk";

export interface Size {
  width: number;
  height: number;
}

interface Pixel {
  x: number;
  y: number;
}

/** Highlighter ink is translucent: the colour's own alpha is scaled by this much. */
const HIGHLIGHTER_ALPHA = 96 / 255;
/** The angle between an arrow's shaft and each of its two wings. */
const WING_ANGLE = Math.PI / 6;

export interface InkColor {
  /** `rgb(r, g, b)`: the alpha is kept apart so that fading can scale it. */
  rgb: string;
  alpha: number;
}

/** Unpacks 0xRRGGBBAA (straight alpha). A highlighter's alpha is scaled down. */
export function inkColor(style: Pick<AnnotationStyle, "tool" | "rgba">): InkColor {
  const packed = style.rgba >>> 0;
  const red = (packed >>> 24) & 0xff;
  const green = (packed >>> 16) & 0xff;
  const blue = (packed >>> 8) & 0xff;
  const alpha = ((packed & 0xff) / 255) * (style.tool === "highlighter" ? HIGHLIGHTER_ALPHA : 1);
  return { rgb: `rgb(${red}, ${green}, ${blue})`, alpha };
}

/** Fractions of the display to its pixels, the way the computer itself places them. */
function toPixels(point: AnnotationPoint, display: Size): Pixel {
  return { x: point.x * (display.width - 1), y: point.y * (display.height - 1) };
}

const round = (value: number) => String(Math.round(value * 100) / 100);
const at = (pixel: Pixel) => `${round(pixel.x)} ${round(pixel.y)}`;

/** A zero-length line: with round caps it draws a dot as wide as the stroke. */
const dot = (pixel: Pixel) => `M${at(pixel)}L${at(pixel)}`;

/** A line through all points, rounded off by quadratic curves that end on the midpoints. */
function smoothPath(points: readonly Pixel[]): string {
  const [first, second] = points;
  const last = points[points.length - 1];
  if (!first || !last) return "";
  if (!second) return dot(first);
  let d = `M${at(first)}`;
  for (let i = 1; i < points.length - 1; i++) {
    const control = points[i];
    const next = points[i + 1];
    if (!control || !next) break;
    d += `Q${at(control)} ${at({ x: (control.x + next.x) / 2, y: (control.y + next.y) / 2 })}`;
  }
  return `${d}L${at(last)}`;
}

/** A shaft with two wings at its tip, each 30 degrees off the shaft. */
function arrowPath(from: Pixel, to: Pixel, width: number): string {
  const distance = Math.hypot(to.x - from.x, to.y - from.y);
  if (distance === 0) return dot(from);
  const wing = Math.min(Math.max(width * 4, 12), distance * 0.55);
  const back = Math.atan2(from.y - to.y, from.x - to.x);
  const tip = (turn: number): Pixel => ({
    x: to.x + wing * Math.cos(back + turn),
    y: to.y + wing * Math.sin(back + turn),
  });
  return `M${at(from)}L${at(to)}M${at(tip(WING_ANGLE))}L${at(to)}L${at(tip(-WING_ANGLE))}`;
}

function rectanglePath(from: Pixel, to: Pixel): string {
  return `M${at(from)}L${at({ x: to.x, y: from.y })}L${at(to)}L${at({ x: from.x, y: to.y })}Z`;
}

/**
 * The SVG path of a stroke, in pixels of the controlled display. Shapes only ever use their
 * first and last point.
 */
export function strokePath(
  style: Pick<AnnotationStyle, "tool" | "widthPx">,
  points: readonly AnnotationPoint[],
  display: Size,
): string {
  const pixels = points.map((point) => toPixels(point, display));
  const first = pixels[0];
  const last = pixels[pixels.length - 1];
  if (!first || !last) return "";
  switch (style.tool) {
    case "arrow":
      return pixels.length < 2 ? dot(first) : arrowPath(first, last, style.widthPx);
    case "rectangle":
      return pixels.length < 2 ? dot(first) : rectanglePath(first, last);
    default:
      return smoothPath(pixels);
  }
}

/** Where a point is on the controlled display, as fractions of the picture's width and height. */
export function pictureFraction(point: AnnotationPoint, display: Size): AnnotationPoint {
  const pixel = toPixels(point, display);
  return { x: pixel.x / display.width, y: pixel.y / display.height };
}

const TAG_MAX_WIDTH = 144;
const TAG_HEIGHT = 20;
const TAG_PADDING = 14;
/** How far the tag sits from the tip, along each axis. */
export const TAG_GAP = 12;

/** About how wide a name tag will be; the real width depends on the font. */
export function estimateTagSize(name: string): Size {
  let width = TAG_PADDING;
  for (const char of name) {
    width += (char.codePointAt(0) ?? 0) >= 0x2e80 ? 11 : 6.5;
  }
  return { width: Math.min(TAG_MAX_WIDTH, Math.ceil(width)), height: TAG_HEIGHT };
}

/**
 * Which side of the tip a tag goes on. By default it sits right of and below the tip; near the
 * right or bottom edge it moves to the other side, if that side has more room.
 */
export function tagFlip(
  fraction: Pixel,
  picture: Size,
  tag: Size,
): { flipX: boolean; flipY: boolean } {
  const flips = (position: number, length: number, extent: number) => {
    const after = length - position * length - TAG_GAP;
    const before = position * length - TAG_GAP;
    return extent > after && before > after;
  };
  return {
    flipX: flips(fraction.x, picture.width, tag.width),
    flipY: flips(fraction.y, picture.height, tag.height),
  };
}
