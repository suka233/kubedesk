import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../../../", import.meta.url));
const output = fileURLToPath(new URL("../wasm/", import.meta.url));
const existingFlags = (
  process.env.CARGO_ENCODED_RUSTFLAGS?.split("\x1f") ?? (process.env.RUSTFLAGS ?? "").split(/\s+/)
).filter(Boolean);
const rustFlags = [
  ...existingFlags,
  `--remap-path-prefix=${homedir()}=user`,
  `--remap-path-prefix=${process.env.CARGO_HOME ?? `${homedir()}/.cargo`}=cargo`,
  `--remap-path-prefix=${root.slice(0, -1)}=.`,
].join("\x1f");
mkdirSync(output, { recursive: true });
function run(command, args) {
  const result = spawnSync(command, args, {
    cwd: root,
    stdio: "inherit",
    env: {
      ...process.env,
      CARGO_PROFILE_RELEASE_SMALL_STRIP: "none",
      CARGO_ENCODED_RUSTFLAGS: rustFlags,
    },
  });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status ?? 1);
}
run("cargo", [
  "build",
  "--locked",
  "-p",
  "kd-web",
  "--target",
  "wasm32-unknown-unknown",
  "--profile",
  "release-small",
]);
// The bindgen CLI must match the locked wasm-bindgen crate exactly; keep a
// project-local copy instead of relying on whatever is installed globally.
function bindgenTool() {
  if (process.env.WASM_BINDGEN) return process.env.WASM_BINDGEN;
  const lock = readFileSync(`${root}Cargo.lock`, "utf8");
  const version = lock.match(/name = "wasm-bindgen"\nversion = "([^"]+)"/)?.[1];
  if (!version) throw new Error("wasm-bindgen is not in Cargo.lock");
  const toolRoot = `${process.env.CARGO_TARGET_DIR ?? `${root}target`}/tools/wasm-bindgen-${version}`;
  const tool = `${toolRoot}/bin/wasm-bindgen`;
  if (!existsSync(tool)) {
    run("cargo", [
      "install",
      "wasm-bindgen-cli",
      "--version",
      version,
      "--locked",
      "--root",
      toolRoot,
    ]);
  }
  return tool;
}
run(bindgenTool(), [
  "--target",
  "web",
  "--out-dir",
  output,
  "--out-name",
  "kd_web",
  `${process.env.CARGO_TARGET_DIR ?? `${root}target`}/wasm32-unknown-unknown/release-small/kd_web.wasm`,
]);
const binary = readFileSync(`${output}kd_web_bg.wasm`);
// Very short paths (container defaults such as /root) also occur in ordinary
// strings, so only distinctive prefixes are checked.
const leakCandidates = [homedir(), root.slice(0, -1)].filter((path) => path.length >= 10);
if (leakCandidates.some((path) => binary.includes(Buffer.from(path)))) {
  throw new Error("The generated WASM contains an unmapped build path");
}
