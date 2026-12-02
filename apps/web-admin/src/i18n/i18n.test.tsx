import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, test } from "vitest";
import { renderApp } from "../test/render";
import { dictionaries, translate } from "./index";

const placeholders = (text: string) => [...text.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();

describe("dictionaries", () => {
  test("define the same keys in both languages", () => {
    expect(Object.keys(dictionaries.zh).sort()).toEqual(Object.keys(dictionaries.en).sort());
  });

  test("use the same placeholders in both languages", () => {
    for (const [key, english] of Object.entries(dictionaries.en)) {
      const chinese = dictionaries.zh[key as keyof typeof dictionaries.zh];
      expect(placeholders(chinese), key).toEqual(placeholders(english));
    }
  });

  test("never leave a message empty", () => {
    for (const locale of ["en", "zh"] as const) {
      for (const [key, text] of Object.entries(dictionaries[locale])) {
        expect(text.trim(), `${locale}:${key}`).not.toBe("");
      }
    }
  });

  test("fills placeholders and keeps unknown ones visible", () => {
    expect(translate("en", "devices.count", { n: 12 })).toBe("12 loaded");
    expect(translate("en", "devices.count")).toBe("{n} loaded");
  });
});

describe("language and theme", () => {
  test("switches the interface language and remembers it", async () => {
    renderApp("/devices", { signedInAs: "admin", locale: "en" });
    const user = userEvent.setup();
    expect(await screen.findByRole("heading", { name: "Devices" })).toBeInTheDocument();

    await user.click(screen.getAllByRole("radio", { name: "中文" })[0] as HTMLElement);

    expect(await screen.findByRole("heading", { name: "设备" })).toBeInTheDocument();
    expect(localStorage.getItem("kd.admin.locale")).toBe("zh");
    expect(document.documentElement.lang).toBe("zh-CN");
  });

  test("applies and remembers the chosen theme", async () => {
    renderApp("/devices", { signedInAs: "admin" });
    const user = userEvent.setup();
    await screen.findByRole("heading", { name: "Devices" });

    await user.click(screen.getAllByRole("radio", { name: "Dark" })[0] as HTMLElement);
    expect(document.documentElement.dataset.theme).toBe("dark");
    expect(localStorage.getItem("kd.admin.theme")).toBe("dark");

    await user.click(screen.getAllByRole("radio", { name: "Light" })[0] as HTMLElement);
    expect(document.documentElement.dataset.theme).toBe("light");
  });
});
