import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync } from "node:fs";
import { displayLaunch } from "./smoke-gpui.mjs";
import { launchAndQuit } from "./launch-and-quit.mjs";

const [app] = process.argv.slice(2);
const data = mkdtempSync("/var/tmp/start-and-quit-");
const launch = (options, launcher, { ARDIA_BACKGROUND, ...env }) => displayLaunch({ ...options, noSandbox: false }, launcher, env);
for (const round of ["first start", "second start, same data"]) {
  const begun = Date.now();
  try {
    await launchAndQuit({ app, data, launch });
    const left = spawnSync("pgrep", ["-fc", `${app}/lib/ardia/ardia`], { encoding: "utf8" }).stdout.trim();
    console.log(`${round}: window up, quit with code 0 after ${((Date.now() - begun) / 1000).toFixed(1)} s, processes left: ${left}`);
  } catch (error) {
    console.log(`${round}: FAILED ${error.message}`);
    process.exitCode = 1;
  }
}
const reports = readdirSync(data, { recursive: true }).filter((name) => String(name).endsWith(".dmp"));
console.log(`crash reports: ${reports.length}`);
