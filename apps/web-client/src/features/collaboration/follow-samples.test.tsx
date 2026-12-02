import type { CollaborationPoint } from "@kubedesk/web-sdk";
import { act, renderHook } from "@testing-library/react";
import type { ReactNode } from "react";
import { describe, expect, test } from "vitest";
import type { SessionApi } from "../../app/connection";
import { I18nProvider } from "../../i18n";
import { LOCAL, person, roomState } from "../../test/collaboration";
import { FakeSession } from "../../test/fakes";
import { useCollaboration } from "./use-collaboration";
import { useFollow } from "./use-follow";

const at = (displayId: string, x: number, y: number): CollaborationPoint => ({ displayId, x, y });

const wrapper = ({ children }: { children: ReactNode }) => (
  <I18nProvider initial="en">{children}</I18nProvider>
);

describe("the operator's cursor", () => {
  test("is no reason to render the session: only the roster is", () => {
    const session = new FakeSession();
    session.collaboration = roomState({
      participants: [LOCAL, person("1", "Me"), person("2", "Alice", { platform: "macos" })],
      mode: "automatic",
      holderId: "2",
      holderDisplayId: "1",
    });
    const api = session as unknown as SessionApi;
    let renders = 0;
    // What the live session reads: the roster and the following state, and no cursor.
    const live = renderHook(
      () => {
        renders++;
        return useFollow(api, useCollaboration(api));
      },
      { wrapper },
    );
    const before = renders;

    for (let i = 1; i <= 30; i++) act(() => session.setHolderPosition(at("1", i / 30, 0.5)));
    act(() => session.setHolderPosition(null));
    expect(renders).toBe(before);

    // A change to the roster, such as the operator moving to another display, still reaches it.
    act(() => session.setCollaboration({ ...session.collaboration, holderDisplayId: "2" }));
    expect(renders).toBeGreaterThan(before);
    expect(live.result.current.operatorDisplayId).toBe("2");
  });
});
