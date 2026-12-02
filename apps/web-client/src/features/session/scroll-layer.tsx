import { useRef } from "react";

/**
 * A transparent layer over the screen that turns a one-finger drag into mouse-wheel scrolling.
 * It exists for touch devices, where the SDK maps a finger to the left mouse button and so has no
 * gesture left over for scrolling.
 */
export function ScrollLayer({ onScroll }: { onScroll(dx: number, dy: number): void }) {
  const last = useRef<{ id: number; x: number; y: number } | null>(null);
  return (
    <div
      data-testid="scroll-layer"
      className="absolute inset-0 z-10 touch-none"
      onPointerDown={(event) => {
        event.currentTarget.setPointerCapture?.(event.pointerId);
        last.current = { id: event.pointerId, x: event.clientX, y: event.clientY };
      }}
      onPointerMove={(event) => {
        const previous = last.current;
        if (!previous || previous.id !== event.pointerId) return;
        // Dragging the content up means scrolling down, so the wheel delta has the opposite sign.
        onScroll(previous.x - event.clientX, previous.y - event.clientY);
        last.current = { id: event.pointerId, x: event.clientX, y: event.clientY };
      }}
      onPointerUp={() => {
        last.current = null;
      }}
      onPointerCancel={() => {
        last.current = null;
      }}
    />
  );
}
