import { useMemo } from "react";
import { encode } from "uqr";

/** Quiet zone around the symbol, in modules. Scanners need at least four. */
const QUIET_ZONE = 4;

/**
 * Draws `value` as a QR code. It is always dark on white, whatever the theme: scanners expect
 * that contrast and many cannot read an inverted code.
 */
export function QrCode({
  value,
  label,
  className,
}: {
  value: string;
  label: string;
  className?: string;
}) {
  const { size, path } = useMemo(() => {
    const { data } = encode(value, { ecc: "M", border: 0 });
    // One rectangle per horizontal run of dark modules keeps the markup small.
    let d = "";
    data.forEach((row, y) => {
      let x = 0;
      while (x < row.length) {
        if (!row[x]) {
          x++;
          continue;
        }
        const start = x;
        while (x < row.length && row[x]) x++;
        d += `M${start + QUIET_ZONE} ${y + QUIET_ZONE}h${x - start}v1h${start - x}z`;
      }
    });
    return { size: data.length + QUIET_ZONE * 2, path: d };
  }, [value]);

  return (
    <svg
      role="img"
      aria-label={label}
      viewBox={`0 0 ${size} ${size}`}
      shapeRendering="crispEdges"
      className={className}
    >
      <rect width={size} height={size} fill="#ffffff" />
      <path d={path} fill="#0b0f1a" />
    </svg>
  );
}
