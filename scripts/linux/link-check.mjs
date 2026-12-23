import { spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readlinkSync, writeFileSync } from "node:fs";
import http from "node:http";
import { basename, join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { CONTROL_PROTOCOL, SOCKET_NAME, captureX11Frame, encodePng, seedSession, statusReady, tryConnectUnix } from "./smoke-gpui.mjs";

const [appimageArg, outArg, engine] = process.argv.slice(2);
const appimage = resolve(appimageArg);
const out = resolve(outArg);
const here = import.meta.dirname;
mkdirSync(out, { recursive: true });
const RESTRICT = "/proc/sys/kernel/apparmor_restrict_unprivileged_userns";
const WEAKER = /^--(no-sandbox|disable-setuid-sandbox|disable-namespace-sandbox|disable-seccomp-filter-sandbox|no-zygote|disable-gpu-sandbox)\b/;
const lines = [];
const say = (text) => {
  lines.push(text);
  console.log(`${engine}: ${text}`);
  writeFileSync(join(out, "result.txt"), lines.join("\n") + "\n");
};
const read = (path) => {
  try { return readFileSync(path, "utf8"); } catch { return ""; }
};
const until = async (seconds, probe) => {
  for (const end = Date.now() + seconds * 1000; ; await sleep(100)) {
    const found = await probe();
    if (found || Date.now() > end) return found || null;
  }
};
const restrict = (value) => {
  const set = spawnSync("sudo", ["sysctl", "-qw", `kernel.apparmor_restrict_unprivileged_userns=${value}`], { encoding: "utf8" });
  if (set.status !== 0 || read(RESTRICT).trim() !== String(value)) throw new Error(`the AppArmor setting didn't take ${value}: ${set.stderr}`);
};
const hits = new Map();
const server = http.createServer((request, answer) => {
  if (request.headers["sec-fetch-dest"] === "document") hits.set(request.url, (hits.get(request.url) ?? 0) + 1);
  answer.setHeader("cache-control", "no-store");
  answer.end(`<!doctype html><link rel="icon" href="data:,"><title>${request.url}</title><body style="background:#dfe8ff"><h1>${request.url}</h1>`);
}).listen(0, "127.0.0.1");
await new Promise((ready) => server.on("listening", ready));
const site = `http://127.0.0.1:${server.address().port}`;

const newHome = (seed = true) => {
  const home = mkdtempSync("/var/tmp/links-");
  const env = {
    PATH: process.env.PATH, HOME: home, DISPLAY: process.env.DISPLAY, XAUTHORITY: process.env.XAUTHORITY, XDG_SESSION_TYPE: "x11",
    XDG_DATA_HOME: join(home, "data"), XDG_CONFIG_HOME: join(home, "config"), XDG_CACHE_HOME: join(home, "cache"), XDG_STATE_HOME: join(home, "state"),
    XDG_RUNTIME_DIR: join(home, "run"), DBUS_SESSION_BUS_ADDRESS: process.env.DBUS_SESSION_BUS_ADDRESS, DBUS_SYSTEM_BUS_ADDRESS: `unix:path=${home}/none`,
    ARDIA_TEST_TELEMETRY_ENDPOINT: "http://127.0.0.1:9/otel/v1/logs", RUST_LOG: "info",
  };
  const data = join(env.XDG_DATA_HOME, "ardia-gpui");
  for (const folder of [env.XDG_CONFIG_HOME, env.XDG_RUNTIME_DIR, data, join(env.XDG_DATA_HOME, "applications")]) mkdirSync(folder, { recursive: true, mode: 0o700 });
  if (seed) seedSession(data);
  const own = spawnSync(appimage, ["--appimage-extract", "ardia.desktop"], { cwd: home, env, encoding: "utf8" });
  const shipped = read(join(home, "squashfs-root/ardia.desktop"));
  if (!/^Exec=AppRun %U$/m.test(shipped)) throw new Error(`the AppImage's desktop entry isn't as expected: ${shipped.slice(0, 200)} ${own.stderr}`);
  const entry = join(env.XDG_DATA_HOME, "applications/ardia.desktop");
  writeFileSync(entry, shipped.replace(/^Exec=AppRun /m, `Exec=${appimage} `));
  writeFileSync(join(env.XDG_CONFIG_HOME, "mimeapps.list"), "[Default Applications]\nx-scheme-handler/http=ardia.desktop\nx-scheme-handler/https=ardia.desktop\n");
  return { home, env, data, entry };
};

const logs = [];
const watched = join(out, "processes.jsonl");
const watcher = spawn("python3", ["-I", join(here, "link-watch.py"), watched], { stdio: ["ignore", "inherit", "inherit"] });
const processes = () => read(watched).split("\n").filter(Boolean).map((line) => JSON.parse(line));
const isBrowserBinary = (one) => /\/lib\/ardia\/ardia$/.test(one.argv[0]) || basename(one.argv[0]) === "ardia";
const isMain = (one) => isBrowserBinary(one) && !one.argv.some((part) => part.startsWith("--type=") || part === "--ardia-hand-off-only");

const start = async (place, extra = []) => {
  const from = Date.now() / 1000;
  const app = spawn(appimage, ["--no-onboarding", ...extra], { cwd: place.home, env: place.env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
  const log = { text: "" };
  logs.push(log);
  for (const stream of [app.stdout, app.stderr]) stream.on("data", (chunk) => (log.text += chunk));
  const client = await until(60, () => tryConnectUnix(join(place.data, SOCKET_NAME)).catch(() => null));
  if (!client) throw new Error(`Ardia didn't start: ${log.text.slice(-600)}`);
  let id = 0;
  const call = (method, params = {}) => client.request(++id, method, params);
  await until(30, () => call("hello", { protocol: CONTROL_PROTOCOL }).catch(() => null));
  if (!(await until(30, async () => statusReady(await call("status").catch(() => null))))) throw new Error("Ardia's window didn't get ready");
  await sleep(2500);
  const main = processes().filter((one) => one.at >= from && isMain(one)).at(-1);
  if (!main) throw new Error("the running Ardia's process wasn't seen");
  const stop = async () => {
    await call("quit").catch(() => {});
    if (!(await until(20, () => app.exitCode !== null || app.signalCode !== null))) process.kill(-app.pid, "SIGKILL");
    return app.exitCode;
  };
  return { app, call, main, stop };
};
const picture = (name) => {
  try { writeFileSync(join(out, `${name}.png`), encodePng(captureX11Frame({ DISPLAY: process.env.DISPLAY, XAUTHORITY: process.env.XAUTHORITY }, join(out, "frame.ppm")))); } catch (error) { say(`no picture ${name}: ${error.message}`); }
};
const run = (command, args, place) => new Promise((done) => {
  const child = spawn(command, args, { cwd: place.home, env: place.env, stdio: ["ignore", "pipe", "pipe"] });
  let text = "", code = null;
  for (const stream of [child.stdout, child.stderr]) stream.on("data", (chunk) => (text += chunk));
  child.on("exit", (status, signal) => (code = signal ?? status));
  const timer = setTimeout(() => { child.stdout.destroy(); child.stderr.destroy(); done({ text, code, late: true }); }, 40_000);
  child.on("close", () => { clearTimeout(timer); done({ text, code, late: false }); });
});

const totals = {};
const pass = async (label, place, running, command, args, wanted, { expect = 1 } = {}) => {
  const before = new Map(hits);
  const from = Date.now() / 1000;
  const result = await run(command, args, place);
  const took = Date.now() / 1000 - from;
  const count = (path) => (hits.get(path) ?? 0) - (before.get(path) ?? 0);
  if (expect) await until(12, () => wanted.every((path) => count(path) >= expect));
  await sleep(expect ? 3000 : 5000);
  const all = processes();
  const parents = new Map(all.map((one) => [one.pid, one.parent]));
  const ofRunning = (pid) => {
    for (let at = pid, steps = 0; at > 1 && steps < 50; at = parents.get(at) ?? 0, steps += 1) if (at === running?.main.pid) return true;
    return false;
  };
  const fresh = all.filter((one) => one.at >= from && isBrowserBinary(one) && !ofRunning(one.pid));
  const secondBrowsers = fresh.filter((one) => isMain(one) || one.argv.some((part) => part.startsWith("--type=")));
  const weaker = fresh.filter((one) => one.argv.some((part) => WEAKER.test(part)));
  const handOffs = new Set(fresh.filter((one) => one.argv.includes("--ardia-hand-off-only")).map((one) => one.pid)).size;
  const extra = [...hits].filter(([path, n]) => !wanted.includes(path) && n !== (before.get(path) ?? 0)).map(([path]) => path);
  const alive = running ? existsSync(`/proc/${running.main.pid}`) : null;
  const counts = wanted.map(count);
  const good = counts.every((n) => n === expect) && !secondBrowsers.length && !weaker.length && !extra.length && alive !== false && !result.late;
  const group = label.replace(/ #\d+$/, "");
  totals[group] ??= [0, 0];
  totals[group][0] += good ? 1 : 0;
  totals[group][1] += 1;
  say(`${good ? "OK " : "BAD"} ${label}: requests ${counts.join("+") || "none wanted"} (wanted ${expect} each), other requests ${extra.length ? extra.join(" ") : 0}, second browsers ${secondBrowsers.length}, weaker sandbox ${weaker.length}, hand-off processes ${handOffs}, ended ${result.late ? "NOT within 40 s" : `after ${took.toFixed(1)} s`}, exit ${result.code}${running ? `, running Ardia ${alive ? "still there" : "GONE"}` : ""}`);
  say(`      said: ${result.text.trim().replaceAll("\n", " | ").slice(0, 700) || "nothing"}`);
  for (const one of [...secondBrowsers, ...weaker]) say(`      process ${one.pid}: ${one.argv.join(" ").slice(0, 300)}`);
  return good;
};

let failed = null;
try {
  if (!existsSync(RESTRICT)) throw new Error("this machine has no AppArmor user namespace setting, so it can't answer");
  say(`AppArmor setting as found: ${read(RESTRICT).trim()}, profiles that let Ardia through: ${spawnSync("sudo", ["grep", "-c", "ardia", "/sys/kernel/security/apparmor/profiles"], { encoding: "utf8" }).stdout.trim()}`);
  const place = newHome();
  restrict(0);
  let running = await start(place);
  const mount = running.main.argv[0].replace(/\/lib\/ardia\/ardia$/, "");
  const child = processes().find((one) => one.argv.includes("--type=zygote") || one.argv.includes("--type=renderer"));
  const space = (pid) => { try { return readlinkSync(`/proc/${pid}/ns/user`); } catch { return "?"; } };
  const renderer = processes().filter((one) => one.argv.includes("--type=renderer")).at(-1);
  say(`running Ardia: pid ${running.main.pid} from ${mount}, mounted: ${read("/proc/mounts").includes(mount)}, started without a sandbox switch: ${!running.main.argv.some((part) => WEAKER.test(part))}`);
  say(`its pages have their own user namespace: main ${space(running.main.pid)}, page ${space(renderer?.pid)}, ${child ? "seen" : "no child seen"}`);
  restrict(1);
  const unshared = spawnSync("unshare", ["-Ur", "true"], { encoding: "utf8" });
  say(`with the setting at 1, unshare -Ur: exit ${unshared.status} ${unshared.stderr.trim()}`);
  const bare = spawnSync("timeout", ["20", `${mount}/lib/ardia/ardia`, "--headless", `--user-data-dir=${join(place.home, "bare")}`, "--dump-dom", "about:blank"], { env: place.env, encoding: "utf8" });
  say(`with the setting at 1, the engine started past the launcher: exit ${bare.status ?? bare.signal}, says: ${(bare.stderr.split("\n").find((line) => /sandbox/i.test(line)) ?? bare.stderr.slice(-200)).slice(0, 260)}`);

  for (let n = 1; n <= 5; n += 1) {
    const path = `/${engine}-one-${n}?a=1&b=${n}`;
    await pass(`one link, gio open #${n}`, place, running, "gio", ["open", site + path], [path]);
    if (n === 1) picture("after-the-first-link");
  }
  if (engine === "new") {
    writeFileSync(join(place.home, "page.html"), "<!doctype html><title>file</title>");
    const spaced = `${site}/spaced one`;
    await pass("a file:// link, desktop entry", place, running, "gio", ["launch", place.entry, `file://${place.home}/page.html`], ["/never"], { expect: 0 });
    await pass("a file:// link, AppImage called directly", place, running, appimage, [`file://${place.home}/page.html`], ["/never"], { expect: 0 });
    await pass("a file:// link with a web link", place, running, "gio", ["launch", place.entry, `${site}/beside-a-file`, `file://${place.home}/page.html`], ["/beside-a-file"], { expect: 0 });
    await pass("a link with a space, desktop entry", place, running, "gio", ["launch", place.entry, spaced], ["/spaced", "/spaced%20one"], { expect: 0 });
    await pass("a link with a space, AppImage called directly", place, running, appimage, [spaced], ["/spaced", "/spaced%20one"], { expect: 0 });
    for (let n = 1; n <= 2; n += 1) {
      const pair = [`/new-two-${n}-a?x=1`, `/new-two-${n}-b?y=2`];
      await pass(`two links at once, desktop entry #${n}`, place, running, "gio", ["launch", place.entry, ...pair.map((path) => site + path)], pair);
    }
    picture("after-all-links");
  }
  const tabs = await running.call("tabs.list").catch((error) => error.message);
  writeFileSync(join(out, "tabs.json"), JSON.stringify(tabs, null, 1));
  say(`the running Ardia quit with ${await running.stop()}`);
  if (engine === "new") {
    await sleep(1500);
    say(`control socket left after the quit: ${existsSync(join(place.data, SOCKET_NAME))}`);
    await pass("no Ardia running, gio open", place, null, "gio", ["open", `${site}/nobody`], ["/nobody"], { expect: 0 });
    await pass("no Ardia running, AppImage called directly", place, null, appimage, [`${site}/nobody-direct`], ["/nobody-direct"], { expect: 0 });
    const crashed = newHome();
    restrict(0);
    running = await start(crashed);
    process.kill(-running.app.pid, "SIGKILL");
    for (const one of processes()) if (one.argv[0].includes(".mount_")) try { process.kill(one.pid, "SIGKILL"); } catch {}
    await sleep(1500);
    restrict(1);
    say(`control socket left after a crash: ${existsSync(join(crashed.data, SOCKET_NAME))}`);
    await pass("Ardia crashed before, AppImage called directly", crashed, null, appimage, [`${site}/after-a-crash`], ["/after-a-crash"], { expect: 0 });
    const plain = newHome();
    running = await start(plain, ["--no-sandbox"]);
    await pass("one link, Ardia itself started with --no-sandbox as in the PR", plain, running, "gio", ["open", `${site}/new-as-in-the-pr`], ["/new-as-in-the-pr"]);
    await running.stop();
  }
} catch (error) {
  failed = error;
  say(`STOPPED: ${error.message}`);
}
say(`RESULT ${failed ? "INCOMPLETE, " : ""}${Object.entries(totals).map(([name, [good, all]]) => `${name}: ${good} of ${all}`).join("; ") || "nothing was checked"}`);
writeFileSync(join(out, "ardia.log"), logs.map((log) => log.text).join("\n=====\n"));
watcher.kill();
server.close();
for (const one of processes()) if (one.argv[0].includes(".mount_")) try { process.kill(one.pid, "SIGKILL"); } catch {}
process.exit(0);
