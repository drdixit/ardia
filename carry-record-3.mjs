import { spawnSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import http from "node:http";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { launch, session } from "./scripts/lib/instance.mjs";

const [lab, out] = process.argv.slice(2);
const PORT = 8128;
let requests = [];
const page = `<!doctype html><title>record</title><script>
fetch("/report", { method: "POST", body: JSON.stringify({ ls: localStorage.getItem("login") }) });
localStorage.setItem("login", "kept");
</script>record`;
const server = http.createServer(async (req, res) => {
  let body = "";
  for await (const part of req) body += part;
  requests.push({ path: req.url, engine: /Chrome\//.test(req.headers["user-agent"] ?? "") ? "chromium" : "webkit", cookie: req.headers.cookie ?? "", body });
  const headers = { "Content-Type": "text/html", "Cache-Control": "no-store" };
  if (req.url === "/" && !(req.headers.cookie ?? "").includes("tok=")) headers["Set-Cookie"] = "tok=v; Path=/; Max-Age=31536000; HttpOnly";
  res.writeHead(200, headers);
  res.end(req.url === "/" ? page : "ok");
});
await new Promise((done) => server.listen(PORT, done));
const until = async (what, test, limit) => { for (const end = Date.now() + limit; Date.now() < end; await sleep(200)) { const v = await test(); if (v) return v; } throw new Error(`timed out: ${what}`); };
const quit = async (instance) => { spawnSync(join(lab, "quit"), [String(instance.pid)]); await until("the quit", () => instance.exited, 30000); };

let template = null;
async function check(name) {
  const data = join(lab, `record-${name}`);
  const record = join(data, "site-data-carry.json");
  const app = join(lab, name, "Ardia.app");
  const seed = session({
    windows: [{ frame: [20, 40, 700, 560] }, { frame: [300, 120, 700, 560] }],
    tabs: [{ id: "wk", windowId: "w1", url: `http://video.test:${PORT}/`, title: "wk" }, { id: "cr", windowId: "w2", url: `http://plain.localhost:${PORT}/other`, title: "cr" }],
    settings: { defaultProfileId: "default", onboardingCompleted: true, restoreSession: true, warnBeforeQuitting: false, warnBeforeClosingWindow: false, engineMode: "automatic", pageEngine: "chromium", engineSwitchCarriesSiteData: true, websiteEngines: { [`http://video.test:${PORT}`]: "webkit" } },
  });
  requests = [];
  let instance = await launch(app, { data, js: "none", ready: false, session: seed, onboarded: true, log: join(out, `record-${name}-1.app.log`) });
  await until("the WebKit page", () => requests.some((r) => r.path === "/report" && r.engine === "webkit"), 60000);
  const own = await until("the record", () => existsSync(record) && readFileSync(record, "utf8").includes("tok"), 40000).catch(() => false);
  await quit(instance);
  if (!own) console.log(`${name}: its own record after 40 s: ${existsSync(record) ? readFileSync(record, "utf8").slice(0, 600) : "none"}; using 0.2.52's`);
  if (!own && !template) throw new Error("no record to use");
  const saved = own ? JSON.parse(readFileSync(record, "utf8")) : structuredClone(template);
  template ??= structuredClone(saved);
  for (const profile of Object.values(saved.profiles)) profile.chromium_store = { file: "12345678-1797000000000000", unsaved: { run: "4242-1797000000000", at: 1797000000000.5 } };
  writeFileSync(record, JSON.stringify(saved));
  const before = Object.values(saved.profiles)[0];

  requests = [];
  instance = await launch(app, { data, js: "none", ready: false, onboarded: true, log: join(out, `record-${name}-2.app.log`) });
  const report = await until("the WebKit page after the restart", () => requests.find((r) => r.path === "/report" && r.engine === "webkit"), 60000);
  const visit = requests.find((r) => r.path === "/" && r.engine === "webkit");
  await sleep(15000);
  await sleep(5000);
  spawnSync("screencapture", ["-x", join(out, `record-${name}-all-sites.png`)]);
  const targets = await fetch(`http://127.0.0.1:${instance.port}/json/list`).then((r) => r.json(), () => []);
  await quit(instance);
  const after = Object.values(JSON.parse(readFileSync(record, "utf8")).profiles)[0];
  console.log(JSON.stringify({
    version: name, stillSignedIn: visit.cookie.includes("tok="), pageStorage: JSON.parse(report.body).ls,
    sitesKept: Object.keys(before.sites).every((site) => site in after.sites), cookiesKept: Object.keys(before.cookies).every((key) => key in after.cookies),
    storageKept: Object.keys(before.storage).every((origin) => origin in after.storage), fieldAfterwards: after.chromium_store ?? "dropped",
    visitedLater: (after.sites["video.test"]?.at?.webkit ?? 0) > (before.sites["video.test"]?.at?.webkit ?? 0),
    chromiumSettingsTab: targets.filter((t) => /^chrome:\/\/settings/.test(t.url)).map((t) => t.url),
  }));
}
for (const name of ["stable", "n9", "n7"]) {
  try { await check(name); } catch (error) { console.log(`${name}: ERROR ${error.message}; requests ${JSON.stringify(requests.slice(0, 6))}`); spawnSync("pkill", ["-KILL", "-f", `^${lab}/${name}/`]); }
}
process.exit(0);
