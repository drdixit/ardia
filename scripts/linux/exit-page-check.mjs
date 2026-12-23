import { spawn, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import http from "node:http";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { CONTROL_PROTOCOL, SOCKET_NAME, captureX11Frame, clickX11, encodePng, seedSession, statusReady, tryConnectUnix } from "./smoke-gpui.mjs";
import { showsCrashed, waitButton } from "./exit-page-look.mjs";
import { freePort } from "../verify-packaged-features.mjs";

const [launcher, outRoot, kind, dumps] = process.argv.slice(2);
const out = resolve(outRoot, `${kind}-${dumps}`);
mkdirSync(out, { recursive: true });
const display = { DISPLAY: process.env.DISPLAY, XAUTHORITY: process.env.XAUTHORITY };
const home = mkdtempSync(`/var/tmp/exit-page-${kind}-`);
const data = join(home, "data");
const begun = Date.now();
const lines = [];
const say = (text) => {
  const line = `${((Date.now() - begun) / 1000).toFixed(1).padStart(6)} s  ${kind}, core dumps ${dumps}: ${text}`;
  lines.push(line);
  console.log(line);
  writeFileSync(join(out, "result.txt"), lines.join("\n") + "\n", "utf8");
};
const until = async (seconds, probe) => {
  for (const end = Date.now() + seconds * 1000; ; await sleep(200)) {
    const found = await probe();
    if (found || Date.now() > end) return found || null;
  }
};
const read = (path) => {
  try { return readFileSync(path, "utf8"); } catch { return ""; }
};
const parentOf = (pid) => Number(/^PPid:\s+(\d+)/m.exec(read(`/proc/${pid}/status`))?.[1] ?? 0);
const ours = (pid) => {
  for (let at = pid; at > 1; at = parentOf(at)) if (at === app.pid) return true;
  return false;
};
const pages = () => readdirSync("/proc").filter((name) => /^\d+$/.test(name)).map(Number).filter((pid) => read(`/proc/${pid}/cmdline`).includes("--type=renderer") && ours(pid));
const stat = (pid) => read(`/proc/${pid}/stat`).split(") ").at(-1).split(" ");
const born = (pid) => stat(pid)[19] ?? null;
const ticks = (pid) => Number(stat(pid)[11] ?? 0) + Number(stat(pid)[12] ?? 0);
const dumping = (pid) => /^CoreDumping:\s+1/m.test(read(`/proc/${pid}/status`));
const there = ({ pid, start }) => born(pid) === start && !["Z", "X"].includes(stat(pid)[0]);
const reports = (folder = join(data, "Chromium")) => {
  try { return readdirSync(folder, { recursive: true }).filter((name) => String(name).endsWith(".dmp")).length; } catch { return 0; }
};
const picture = (name) => {
  const image = captureX11Frame(display, join(home, "frame.ppm"));
  writeFileSync(join(out, `${name}.png`), encodePng(image));
  return image;
};
const TITLE = `exit-page-${kind}`;
const server = http.createServer((_, answer) => answer.end(`<!doctype html><title>${TITLE}</title><body style="margin:0;background:#dfe8ff;height:3000px"><h1>${TITLE}</h1><script>addEventListener("pointerdown",()=>{if(${kind === "loop"})for(;;);})</script>`)).listen(0, "127.0.0.1");
await new Promise((ready) => server.on("listening", ready));
const url = `http://127.0.0.1:${server.address().port}/`;
mkdirSync(data, { mode: 0o700 });
mkdirSync(join(home, "run"), { mode: 0o700 });
seedSession(data);
const port = await freePort();
const env = { PATH: process.env.PATH, HOME: home, XDG_RUNTIME_DIR: join(home, "run"), XDG_SESSION_TYPE: "x11", ...display, DBUS_SESSION_BUS_ADDRESS: process.env.DBUS_SESSION_BUS_ADDRESS, DBUS_SYSTEM_BUS_ADDRESS: `unix:path=${join(home, "none")}`, ARDIA_DATA_DIR: data, ARDIA_TEST_INPUT: "1", ARDIA_TEST_TELEMETRY_ENDPOINT: "http://127.0.0.1:9/otel/v1/logs", RUST_LOG: "info", ...(process.env.ARDIA_CORE_DUMPS ? { ARDIA_CORE_DUMPS: process.env.ARDIA_CORE_DUMPS } : {}) };
const app = spawn(launcher, ["--no-onboarding", "--ozone-platform=x11", `--remote-debugging-port=${port}`], { env, stdio: ["ignore", "pipe", "pipe"] });
let log = "";
for (const stream of [app.stdout, app.stderr]) stream.on("data", (chunk) => (log += chunk));

let verdict = "NO ANSWER";
let film = null;
try {
  const client = await until(60, () => tryConnectUnix(join(data, SOCKET_NAME)).catch(() => null));
  if (!client) throw new Error("no control socket");
  let id = 0;
  const call = (method, params = {}) => client.request(++id, method, params);
  const soft = (method, params) => call(method, params).catch(() => null);
  if (!(await until(30, () => soft("hello", { protocol: CONTROL_PROTOCOL }))) || !(await until(30, async () => statusReady(await soft("status"))))) throw new Error("the app didn't get ready");
  await call("new_tab", { url });
  const tab = await until(30, async () => [(await soft("tabs.list")) ?? []].flatMap((all) => all.tabs ?? all).find((one) => one.title === TITLE && one.loading === false));
  if (!tab) throw new Error(`the test page didn't load: ${JSON.stringify(await soft("tabs.list")).slice(0, 300)}`);
  await sleep(1500);
  if (showsCrashed(picture("1-page"))) throw new Error("the page looks crashed before the test");
  const reportsBefore = reports();
  if (process.env.FILM) {
    film = spawn("ffmpeg", ["-loglevel", "error", "-y", "-f", "x11grab", "-framerate", "60", "-video_size", "1280x820", "-i", `${process.env.DISPLAY}+0,102`, "-c:v", "libx264", "-preset", "ultrafast", "-crf", "18", "-pix_fmt", "yuv420p", join(out, "film.mp4")], { stdio: ["pipe", "ignore", "inherit"] });
    await sleep(1500);
    say("FILM starts here");
  }
  const outcome = async () => {
    const crashed = Boolean(await until(10, () => showsCrashed(captureX11Frame(display, join(home, "frame.ppm")))));
    const written = Boolean(await until(10, () => reports() > reportsBefore));
    picture("6-outcome");
    say(`the page shows as crashed: ${crashed ? "yes" : "NO"}; our crash report was written: ${written ? "yes" : "NO"}`);
    return crashed && written;
  };
  const page = { x: 640, y: 420 };
  let victim = null;
  if (kind === "dead") {
    const target = await until(10, async () => (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).find((one) => one.type === "page" && one.url === url));
    const socket = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((opened, failed) => { socket.onopen = opened; socket.onerror = () => failed(new Error("DevTools refused")); });
    socket.send(JSON.stringify({ id: 1, method: "Page.crash" }));
    const alive = new Map(pages().map((pid) => [pid, born(pid)]));
    if (dumps === "ubuntu" || dumps === "small") {
      const since = Date.now();
      let seen = false;
      const over = await until(12, () => {
        seen ||= pages().some(dumping);
        return [...alive].find(([pid, start]) => !there({ pid, start }));
      });
      say(over ? `the crashed page's process ended by itself after ${((Date.now() - since) / 1000).toFixed(1)} s, CoreDumping seen: ${seen ? "yes" : "no"}` : `the crashed page's process is still there after 12 s, CoreDumping seen: ${seen ? "yes" : "no"}`);
      if (over) {
        const good = await outcome();
        verdict = good ? "with this machine's own setting a crashed page ends by itself, so nobody needs Exit page" : "BAD: a normal crash";
        throw new Error("done");
      }
    }
    if (dumps === "off") {
      const ended = await until(20, () => [...alive].find(([pid, start]) => !there({ pid, start })));
      await sleep(1000);
      picture("2-crashed");
      say(ended ? "the crashed page's process ended by itself, as it should" : "the crashed page's process is still there after 20 s");
      const good = await outcome();
      verdict = ended && good ? "OK: a normal crash ends by itself, shows as crashed and is reported" : "BAD: a normal crash";
      throw new Error("done");
    }
    const pid = await until(15, () => pages().find(dumping));
    if (!pid) throw new Error("no page process is writing a core dump, so this machine can't answer it");
    socket.close();
    await sleep(1000);
    victim = { pid, start: born(pid) };
    say(`page process ${pid} crashed and is writing its core dump (CoreDumping: 1)`);
    clickX11(display, page, 1);
  } else {
    clickX11(display, page, 1);
    const used = new Map(pages().map((pid) => [pid, ticks(pid)]));
    await sleep(2000);
    const busy = pages().map((pid) => ({ pid, ticks: ticks(pid) - (used.get(pid) ?? 0) })).sort((a, b) => b.ticks - a.ticks)[0];
    if (!busy || busy.ticks < 100) throw new Error(`no page process is busy: ${JSON.stringify(busy)}`);
    victim = { pid: busy.pid, start: born(busy.pid) };
    say(`page process ${busy.pid} is stuck in an endless loop`);
  }
  const asked = Date.now();
  picture("2-stuck");
  const at = await until(40, () => waitButton(captureX11Frame(display, join(home, "frame.ppm"))));
  picture("3-message");
  if (!at) throw new Error("the message didn't appear within 40 s of the click");
  say(`the "Page Unresponsive" message appeared ${((Date.now() - asked) / 1000).toFixed(0)} s after the click; Exit page is at ${at.x},${at.y}`);
  const chosen = Date.now();
  clickX11(display, at, 1);
  await sleep(700);
  picture("4-after-exit");
  let began = null;
  const gone = await until(30, () => {
    if (!began && kind === "loop" && dumping(victim.pid)) say(`${((began = Date.now()) - chosen) / 1000} s after Exit page the stuck page crashed and is writing a core dump`);
    return !there(victim);
  });
  const seconds = ((Date.now() - chosen) / 1000).toFixed(1);
  picture("5-later");
  if (gone) {
    say(`Exit page ended the process after ${seconds} s`);
    const good = await outcome();
    verdict = `${good ? "OK" : "BAD"}: Exit page ended ${kind === "loop" ? "a page that was stuck" : "the dead page"}`;
  } else {
    say(`${seconds} s after Exit page the same process is still there, CoreDumping ${dumping(victim.pid) ? 1 : 0}`);
    const closing = Date.now();
    await call("run", { command: "closeTab", tab: tab.id }).catch((error) => say(`closing the tab answered: ${error.message}`));
    const closed = await until(20, () => !there(victim));
    say(closed ? `closing the tab ended it after ${((Date.now() - closing) / 1000).toFixed(1)} s` : "20 s after closing the tab it is still there");
    verdict = kind === "loop" ? `BAD: Exit page did not end a page that was only stuck; closing the tab ${closed ? "ends it" : "doesn't either"}` : `BAD: Exit page does nothing on a dead page; closing the tab ${closed ? "ends it" : "doesn't either"}`;
  }
} catch (error) {
  if (error.message !== "done") say(`stopped: ${error.message}`);
}
if (film) {
  await sleep(2500);
  const saved = new Promise((done) => film.on("close", done));
  film.stdin.end("q");
  await saved;
}
say(`RESULT ${verdict}`);
writeFileSync(join(out, "ardia.log"), log, "utf8");
server.close();
for (const pid of pages()) try { process.kill(pid, "SIGKILL"); } catch {}
app.kill("SIGKILL");
process.exit(0);
