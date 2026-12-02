import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, test, vi } from "vitest";
import { ScrollLayer } from "./scroll-layer";

describe("touch scrolling layer", () => {
  test("dragging up scrolls down and dragging left scrolls right", () => {
    const onScroll = vi.fn();
    render(<ScrollLayer onScroll={onScroll} />);
    const layer = screen.getByTestId("scroll-layer");

    fireEvent.pointerDown(layer, { pointerId: 1, clientX: 100, clientY: 200 });
    fireEvent.pointerMove(layer, { pointerId: 1, clientX: 90, clientY: 150 });
    expect(onScroll).toHaveBeenLastCalledWith(10, 50);

    fireEvent.pointerMove(layer, { pointerId: 1, clientX: 90, clientY: 170 });
    expect(onScroll).toHaveBeenLastCalledWith(0, -20);
  });

  test("moving without a finger down does nothing", () => {
    const onScroll = vi.fn();
    render(<ScrollLayer onScroll={onScroll} />);
    fireEvent.pointerMove(screen.getByTestId("scroll-layer"), {
      pointerId: 1,
      clientX: 1,
      clientY: 1,
    });
    expect(onScroll).not.toHaveBeenCalled();
  });
});
