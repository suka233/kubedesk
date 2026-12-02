import { act, screen } from "@testing-library/react";
import type { FakeSession } from "./fakes";
import { fakeCreateClient } from "./fakes";
import { renderApp } from "./render";

/** Connects the app to `session` and waits until the live screen with its toolbar is up. */
export async function goLive(session: FakeSession, locale: "en" | "zh" = "en") {
  const fake = fakeCreateClient({ session });
  const app = renderApp("/", { createClient: fake.create, locale });
  await screen.findByRole("button", locale === "en" ? { name: "Connect" } : { name: "连接" });
  await act(async () => {
    await app.services.connection.start({ peerId: "a1234567", password: "" });
  });
  await act(async () => {
    await app.history.push("/session");
  });
  await screen.findByRole("toolbar");
  return app;
}
