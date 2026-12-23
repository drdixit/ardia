import { spawn, spawnSync } from "node:child_process";
import { openSync } from "node:fs";
const [limit, log, command, ...args] = process.argv.slice(2);
const file = openSync(log, "w");
const child = spawn(command, args, { stdio: ["ignore", file, file], detached: process.platform !== "win32" });
let late = false;
const stop = () => {
  if (process.platform === "win32") spawnSync("taskkill", ["/F", "/T", "/PID", String(child.pid)], { stdio: "ignore", timeout: 30_000 });
  else process.kill(-child.pid, "SIGKILL");
};
setTimeout(() => {
  late = true;
  stop();
  setTimeout(() => process.exit(124), 10_000);
}, Number(limit) * 1000).unref();
child.on("error", (error) => {
  console.log(`can't start ${command}: ${error.message}`);
  process.exit(127);
});
child.on("exit", (code) => process.exit(late ? 124 : (code ?? 1)));
