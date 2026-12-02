import type { CollaborationParticipant } from "@kubedesk/web-sdk";
import type { CSSProperties } from "react";

/**
 * The eight participant hues. Red is left out on purpose: it means an error everywhere else.
 * The same values live in `styles.css` as `--c-p0` … `--c-p7` (and their `-fg` text colours),
 * which is what components read; a test keeps the two in step.
 *
 * The values are defined by `ParticipantPalette` in the shared Flutter package
 * (`flutter_packages/kd_ui/lib/src/participant_palette.dart`). Change them there and here
 * together; `palette-sync.test.ts` fails when the two copies differ.
 */
export const PARTICIPANT_COLORS = {
  light: ["#2563eb", "#ba5209", "#16803c", "#7c3aed", "#0e7c86", "#b02a9e", "#9a6700", "#5f7f0a"],
  dark: ["#6c9bff", "#ff9b4a", "#4cc27f", "#a98bff", "#3cc4d2", "#e57bd4", "#e0b73d", "#a9cc4b"],
} as const;

export const PARTICIPANT_COLOR_COUNT = 8;

/**
 * The person at the controlled computer is not one of the eight: a neutral slate, so that it can
 * never be taken for the first participant. Lives in `styles.css` as `--c-pl` and `--c-pl-fg`.
 * As with the eight hues, `ParticipantPalette.localLight` and `localDark` in the shared Flutter
 * package are the reference.
 */
export const LOCAL_COLORS = { light: "#4b5565", dark: "#a3acba" } as const;

const LIGHT_TEXT = "#ffffff";
const DARK_TEXT = "#0e1117";

/** The slot of a host-assigned colour index; groups of more than eight people reuse colours. */
export function paletteSlot(colorIndex: number): number {
  const n = Number.isFinite(colorIndex) ? Math.trunc(colorIndex) : 0;
  return ((n % PARTICIPANT_COLOR_COUNT) + PARTICIPANT_COLOR_COUNT) % PARTICIPANT_COLOR_COUNT;
}

function luminance(hex: string): number {
  const channel = (offset: number) => {
    const value = Number.parseInt(hex.slice(offset, offset + 2), 16) / 255;
    return value <= 0.03928 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * channel(1) + 0.7152 * channel(3) + 0.0722 * channel(5);
}

/** WCAG contrast ratio between two `#rrggbb` colours. */
export function contrastRatio(a: string, b: string): number {
  const x = luminance(a);
  const y = luminance(b);
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
}

/** Whichever of white and near-black reads better on `background`. */
export function readableOn(background: string): string {
  return contrastRatio(background, LIGHT_TEXT) >= contrastRatio(background, DARK_TEXT)
    ? LIGHT_TEXT
    : DARK_TEXT;
}

/** Custom properties that give an element its owner's colour: `var(--p)` and `var(--p-fg)`. */
export function participantStyle(colorIndex: number): CSSProperties {
  const slot = paletteSlot(colorIndex);
  return {
    "--p": `var(--c-p${slot})`,
    "--p-fg": `var(--c-p${slot}-fg)`,
  } as CSSProperties;
}

/** The colour of whoever `participant` is: the slate for the person at the computer. */
export function identityStyle(
  participant: Pick<CollaborationParticipant, "kind" | "colorIndex">,
): CSSProperties {
  if (participant.kind === "local") {
    return { "--p": "var(--c-pl)", "--p-fg": "var(--c-pl-fg)" } as CSSProperties;
  }
  return participantStyle(participant.colorIndex);
}
