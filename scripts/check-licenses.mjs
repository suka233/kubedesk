import { execFileSync } from "node:child_process";
import satisfies from "spdx-satisfies";

const allowed = [
  "MIT",
  "Apache-2.0",
  "Apache-2.0 WITH LLVM-exception",
  "BSD-2-Clause",
  "BSD-3-Clause",
  "ISC",
  "Zlib",
  "MPL-2.0",
  "Unicode-3.0",
  "Unicode-DFS-2016",
  "CC0-1.0",
  "0BSD",
  "BSL-1.0",
  "CDLA-Permissive-2.0",
];

const output = execFileSync("pnpm", ["licenses", "list", "--prod", "--json"], {
  encoding: "utf8",
}).trim();
const licenses = output === "No licenses in packages found" ? {} : JSON.parse(output);

let packageCount = 0;
for (const [expression, packages] of Object.entries(licenses)) {
  packageCount += packages.reduce((count, { versions }) => count + versions.length, 0);
  let accepted = false;
  try {
    accepted = satisfies(expression, allowed);
  } catch {
    // Missing or invalid SPDX expressions require an explicit license review.
  }
  if (!accepted) {
    const names = packages.map(({ name, versions }) => `${name}@${versions.join("/")}`).join(", ");
    console.error(`Disallowed production license ${expression}: ${names}`);
    process.exitCode = 1;
  }
}

if (!process.exitCode) {
  console.log(`Production dependency licenses passed (${packageCount} packages).`);
}
