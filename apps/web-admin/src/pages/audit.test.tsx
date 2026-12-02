import { screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { HttpResponse, http } from "msw";
import { expect, test, vi } from "vitest";
import { server } from "../mocks/node";
import { renderApp } from "../test/render";

const CSV_HEADER = "id,at,type,actor,device_id,detail";

async function downloadAuditCsv(): Promise<Uint8Array> {
  const createObjectURL = vi.spyOn(URL, "createObjectURL").mockReturnValue("blob:audit");
  vi.spyOn(URL, "revokeObjectURL").mockImplementation(() => undefined);
  vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => undefined);
  renderApp("/audit", { signedInAs: "admin" });
  await userEvent.setup().click(await screen.findByRole("button", { name: "Export CSV" }));
  await screen.findByText("Export downloaded");

  expect(createObjectURL).toHaveBeenCalledTimes(1);
  const blob = createObjectURL.mock.calls[0]?.[0] as Blob;
  return new Uint8Array(await blob.arrayBuffer());
}

test("downloads the server's UTF-8 audit CSV byte for byte", async () => {
  const csv = `\uFEFF${CSV_HEADER}\r\n1,2026-01-01T00:00:00Z,device_registered,,,设备\r\n`;
  server.use(
    http.get("/api/v1/audit/export", () => {
      return new HttpResponse(csv, { headers: { "Content-Type": "text/csv; charset=utf-8" } });
    }),
  );

  expect(Array.from(await downloadAuditCsv())).toEqual(Array.from(new TextEncoder().encode(csv)));
});

test("the preview audit CSV starts with one BOM followed by the column headings", async () => {
  const bytes = await downloadAuditCsv();
  const prefix = Array.from(new TextEncoder().encode(`\uFEFF${CSV_HEADER}\n`));
  expect(Array.from(bytes.slice(0, prefix.length))).toEqual(prefix);
});
