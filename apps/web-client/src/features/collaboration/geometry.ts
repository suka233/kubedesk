export interface Size {
  width: number;
  height: number;
}

export interface Box extends Size {
  left: number;
  top: number;
}

/** Where a picture of `content` size sits inside `box` when scaled to fit and centred. */
export function containedBox(box: Box, content: Size): Box {
  const scale = Math.min(box.width / content.width, box.height / content.height);
  if (!(scale > 0 && Number.isFinite(scale)))
    return { left: box.left, top: box.top, width: 0, height: 0 };
  const width = content.width * scale;
  const height = content.height * scale;
  return {
    left: box.left + (box.width - width) / 2,
    top: box.top + (box.height - height) / 2,
    width,
    height,
  };
}

/** A point in the contained picture as fractions of the display, or null on the letterbox. */
export function toDisplayFraction(
  box: Box,
  content: Size,
  clientX: number,
  clientY: number,
): { x: number; y: number } | null {
  const picture = containedBox(box, content);
  if (picture.width === 0 || picture.height === 0) return null;
  const x = (clientX - picture.left) / picture.width;
  const y = (clientY - picture.top) / picture.height;
  if (x < 0 || x > 1 || y < 0 || y > 1) return null;
  return { x, y };
}

/** Where a point given as fractions of the display lands on screen: the inverse of the above. */
export function fromDisplayFraction(
  box: Box,
  content: Size,
  x: number,
  y: number,
): { x: number; y: number } | null {
  const picture = containedBox(box, content);
  if (picture.width === 0 || picture.height === 0) return null;
  return { x: picture.left + x * picture.width, y: picture.top + y * picture.height };
}

/** Keeps a fraction inside the display. */
export function clampFraction(value: number): number {
  return Math.min(1, Math.max(0, value));
}
