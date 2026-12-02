import { readFileSync } from "node:fs";
import { beforeAll, expect, test } from "vitest";
import { decode_mux, encode_mux, initSync, key_usage } from "../wasm/kd_web.js";

beforeAll(() => {
  initSync({ module: readFileSync(new URL("../wasm/kd_web_bg.wasm", import.meta.url)) });
});

test("shared WASM mux codec produces the native network byte order", () => {
  expect([...encode_mux(1, 1, new Uint8Array())]).toEqual([1, 0, 0, 0, 1, 0, 0, 0, 0]);
  const frame = encode_mux(2, 0x1020304, new Uint8Array([5, 6, 7]));
  expect(JSON.parse(decode_mux(frame))).toEqual({
    kind: 2,
    streamId: 0x1020304,
    payload: [5, 6, 7],
  });
  const malformed = new Uint8Array(frame);
  malformed[8] = 9;
  expect(() => decode_mux(malformed)).toThrow();
  expect(() => encode_mux(6, 1, new Uint8Array(4))).toThrow();
  expect(() => encode_mux(2, 0, new Uint8Array())).toThrow();
  expect(() => encode_mux(2, 1, new Uint8Array(16_385))).toThrow();
});

test("keyboard codes retain HID pages, international keys and modifier identity", () => {
  expect(key_usage("KeyA")).toBe(0x070004);
  expect(key_usage("ControlLeft")).toBe(0x0700e0);
  expect(key_usage("ControlRight")).toBe(0x0700e4);
  expect(key_usage("IntlYen")).toBe(0x070089);
  expect(key_usage("AudioVolumeUp")).toBe(0x0c00e9);
  expect(key_usage("F24")).toBe(0x070073);
  expect(key_usage("Unidentified")).toBe(0);
});
