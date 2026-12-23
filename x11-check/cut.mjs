import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const at = (name) => fileURLToPath(new URL(name, import.meta.url));
const text = readFileSync(at("../scripts/password-edit-check.mjs"), "utf8");
const only = (where, mark) => {
  if (where.split(mark).length !== 2) throw new Error(`password-edit-check.mjs has changed: "${mark.trim().slice(0, 80)}" is there ${where.split(mark).length - 1} times`);
  return where.indexOf(mark);
};
const between = (from, to) => text.slice(only(text, from), only(text, to));
const swap = (where, pairs) => pairs.reduce((left, [old, now]) => (only(left, old), left.replace(old, () => now)), where);
const first = swap(between("const WAIT_MS = 30_000;", "function sessionFor("), [["const WAIT_MS = 30_000;", "const WAIT_MS = 75_000;"]]);
const linux = swap(between("async function openOnLinux(", "function loginSite("), [
  ["async function openOnLinux(app, url) {", "async function openOnLinux(app, url, { scratch, name, debug, more = [] }) {"],
  ['import("./linux/smoke-gpui.mjs")', 'import("../scripts/linux/smoke-gpui.mjs")'],
  ['import("./linux/reauth-check.mjs")', 'import("../scripts/linux/reauth-check.mjs")'],
  ['new URL("./linux/a11y_tree.py", import.meta.url)', 'new URL("../scripts/linux/a11y_tree.py", import.meta.url)'],
  ['  const scratch = mkdtempSync(join(tmpdir(), "pe-"));\n', ""],
  ["    await control?.call(\"quit\", undefined, 5000);\n", "    await control?.call(\"quit\", undefined, 5000);\n    for (const end = Date.now() + 12_000; control && !exited && Date.now() < end;) await sleep(100);\n"],
  ["    rmSync(scratch, { recursive: true, force: true });\n", ""],
  ["mkdirSync(data, { mode: 0o700 });", "mkdirSync(data, { recursive: true, mode: 0o700 });\n    rmSync(join(data, SOCKET_NAME), { force: true });"],
  ["`--remote-debugging-port=${port}`];", "...(debug ? [`--remote-debugging-port=${port}`] : []), \"--enable-logging=stderr\", \"--vmodule=profile_manager=1\", ...more];"],
  ["launcher: layout.launcher, args", "launcher: withPicker(layout.launcher, scratch), args"],
  ["mkdirSync(path, { mode: 0o700 });\n", "mkdirSync(path, { recursive: true, mode: 0o700 });\n    const own = fileURLToPath(new URL(\"./session.sh\", import.meta.url));\n    if (plan.args.filter((one) => one.endsWith(\"/keyring-session\")).length !== 1) throw new Error(\"the launch plan has changed\");\n    plan.args = plan.args.map((one) => (one.endsWith(\"/keyring-session\") ? own : one));\n    plan.env.TEST_WORD = join(scratch, \"word\");\n"],
  ["const child = spawn(", 'const file = join(scratch, `app-${name}.log`);\n    const log = openSync(file, "a");\n    const child = spawn('],
  ['detached: true, stdio: "ignore" }', 'detached: true, stdio: ["ignore", log, log] }'],
  ["return { control, port, tree, unlock, picture, record, close };", "const { settingsOrigin } = await import(\"../scripts/linux/reauth-check.mjs\");\n    const settingsAt = () => settingsOrigin(spawnSync(\"xwininfo\", [\"-root\", \"-tree\"], { env, encoding: \"utf8\", timeout: 20_000 }).stdout ?? \"\");\n    const question = () => viewableWindow(spawnSync(\"xwininfo\", [\"-name\", CONFIRM_TITLE], { env, encoding: \"utf8\", timeout: 20_000 }).stdout ?? \"\")?.id ?? null;\n    return { control, port, tree, unlock, picture, close, question, settingsAt, scratch, data, file, ended: () => exited };"],
]);
const forms = swap(between("function loginSite(", "async function withoutSettings("), [
  [`page.eval('document.readyState === "complete"')`, `page.eval('document.readyState === "complete" && Boolean(document.querySelector("[name=password]"))')`],
]);
writeFileSync(at("./core.mjs"), `import { spawn, spawnSync } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, openSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { GpuiControl, gpuiSeedSession } from "../scripts/benchmarks/desktop/gpui-driver.mjs";
import { devtools, freePort } from "../scripts/lib/instance.mjs";
import { openPage } from "../scripts/verify-packaged-features.mjs";
import { withPicker } from "./watch.mjs";

${first}
${between("function sessionFor(", "async function openOnMac(")}
${linux}
${forms}
export { filledPassword, isField, loginSite, openEntry, openOnLinux, saveLogin, settingsOf, shownPassword, until };
`);
