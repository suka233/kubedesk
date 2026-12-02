const { spawn } = require("node:child_process");
const { createInterface } = require("node:readline");
const { once } = require("node:events");

let child;
let lines;
exports.nativeStep = async (request) => {
  if (!child) {
    const executable = process.env.KD_CRYPTO_BRIDGE;
    if (!executable) throw new Error("Run the WASM test script to build and select the native responder");
    child = spawn(executable, [], { stdio: ["pipe", "pipe", "inherit"] });
    await once(child, "spawn");
    lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  }
  child.stdin.write(`${request}\n`);
  const line = await lines.next();
  if (line.done) throw new Error("Native responder exited before returning a vector");
  return line.value;
};
exports.nativeStop = async () => {
  if (child) { child.stdin.end(); await once(child, "exit"); child = undefined; }
};
