// Runs the loopback stack until interrupted, for trying the page by hand.
//   pnpm --filter @kubedesk/web-client build:app && node apps/web-client/e2e/dev-stack.mjs
import { join } from "node:path";
import {
  repoRoot,
  startStack,
  TEST_ACCOUNT,
  TEST_DEVICE_ID,
  TEST_DEVICE_PASSWORD,
} from "./stack.mjs";

const stack = await startStack({
  logDir: join(process.env.KD_STACK_LOGS ?? join(repoRoot, "target/web-client-stack")),
  vite: process.env.KD_VITE !== "0",
});
console.log(`Built page : ${stack.origin}/web/`);
if (stack.viteOrigin) console.log(`Vite page  : ${stack.viteOrigin}/web/`);
console.log(`Device     : ${TEST_DEVICE_ID} / ${TEST_DEVICE_PASSWORD}`);
console.log(`Account    : ${TEST_ACCOUNT.username} / ${TEST_ACCOUNT.password}`);
const quit = async () => {
  await stack.stop();
  process.exit(0);
};
process.on("SIGINT", quit);
process.on("SIGTERM", quit);
setInterval(() => {}, 1 << 30);
