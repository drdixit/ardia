import { spawnSync } from "node:child_process";
import { existsSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import http from "node:http";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { launch, session } from "./scripts/lib/instance.mjs";
const [lab, out] = process.argv.slice(2);
const PORT = 8138, SITE = `http://video.test:${PORT}`;
let reports = [], mode = "keep", value = "";
const server = http.createServer(async (req, res) => {
  let body = "";
  for await (const part of req) body += part;
  const engine = /Chrome\//.test(req.headers["user-agent"] ?? "") ? "chromium" : "webkit";
  if (req.url === "/report") reports.push({ engine, ...JSON.parse(body) });
  const headers = { "Content-Type": "text/html", "Cache-Control": "no-store" };
  if (req.url === "/" && !(req.headers.cookie ?? "").includes("tok=")) headers["Set-Cookie"] = "tok=v; Path=/; Max-Age=31536000";
  res.writeHead(200, headers);
  res.end(req.url === "/" ? `<!doctype html><title>carry</title><script>const found = localStorage.getItem("login"); if (${JSON.stringify(mode)} === "set") localStorage.setItem("login", ${JSON.stringify(value)}); if (${JSON.stringify(mode)} === "out") localStorage.removeItem("login"); fetch("/report", { method: "POST", body: JSON.stringify({ found, now: localStorage.getItem("login") }) });</script>carry` : "ok");
});
await new Promise((done) => server.listen(PORT, done));
const until = async (what, test, limit) => { for (const end = Date.now() + limit; Date.now() < end; await sleep(100)) { const v = await test(); if (v) return v; } throw new Error(`timed out: ${what}`); };
const settings = (engine) => ({ defaultProfileId: "default", onboardingCompleted: true, restoreSession: true, warnBeforeQuitting: false, warnBeforeClosingWindow: false, engineMode: "automatic", pageEngine: "chromium", engineSwitchCarriesSiteData: true, websiteEngines: engine === "webkit" ? { [SITE]: "webkit" } : {} });
const rounds = Number(process.env.LOSS_ROUNDS ?? 4);
for (const name of process.env.LOSS_APPS.split(",")) {
  const tally = { rounds: 0, sharedBefore: 0, keptAfterLoss: 0, keptOneStartLater: 0, signOutReachedWebKit: 0, signOutTried: 0, errors: 0 };
  for (let n = 1; n <= rounds; n++) {
    const data = join(lab, `loss-${name}-${n}`), record = join(data, "site-data-carry.json");
    let starts = 0;
    const visit = async (engine, what, wait = 12000) => {
      mode = what; reports = [];
      const seed = session({ windows: [{ frame: [20, 40, 700, 560] }], tabs: [{ id: "wk", url: `${SITE}/`, title: "carry" }], settings: settings(engine) });
      const app = await launch(join(lab, name, "Ardia.app"), { data, js: "none", ready: false, session: seed, onboarded: true, log: join(out, `loss-${name}-${n}-${++starts}.app.log`) });
      try {
        const seen = await until(`the page in ${engine}`, () => reports.find((r) => r.engine === engine), 60000);
        await sleep(wait);
        spawnSync(join(lab, "quit"), [String(app.pid)]);
        await until("the quit", () => app.exited, 30000);
        return seen.found;
      } catch (error) { try { process.kill(app.pid, "SIGKILL"); } catch {} throw error; }
    };
    const shared = () => existsSync(record) && Object.values(JSON.parse(readFileSync(record, "utf8")).profiles).some((p) => JSON.stringify(p.storage?.[SITE] ?? {}).includes("login"));
    try {
      value = `v-${name}-${n}`;
      await visit("webkit", "set");
      await visit("webkit", "keep");
      const inChromium = await visit("chromium", "keep");
      const back = await visit("webkit", "keep");
      if (inChromium === value && back === value && shared()) tally.sharedBefore++;
      const store = join(data, "Chromium/Default/Local Storage");
      renameSync(store, join(lab, `lost-${name}-${n}`));
      const after = await visit("webkit", "keep"), later = await visit("webkit", "keep");
      if (after === value) tally.keptAfterLoss++;
      if (later === value) tally.keptOneStartLater++;
      let line = `${name} ${n}: in Chromium ${JSON.stringify(inChromium)}, back in WebKit ${JSON.stringify(back)}, shared in the record ${shared()}; Chromium's storage taken away: WebKit has ${JSON.stringify(after)}, one start later ${JSON.stringify(later)}`;
      if (later === value) {
        const again = await visit("chromium", "keep");
        await visit("webkit", "keep");
        if (again === value) {
          tally.signOutTried++;
          await visit("chromium", "out", 15000);
          const gone = await visit("webkit", "keep");
          if (gone === null) tally.signOutReachedWebKit++;
          line += `; then signed out in Chromium: WebKit has ${JSON.stringify(gone)}`;
        } else line += `; Chromium has ${JSON.stringify(again)} afterwards, so no sign-out was tried`;
      }
      console.log(line);
      tally.rounds++;
    } catch (error) { tally.errors++; console.log(`${name} ${n}: ERROR in start ${starts}: ${error.message}; reports ${JSON.stringify(reports.slice(0, 4))}`); }
  }
  console.log(`${name}: ${JSON.stringify(tally)}`);
}
process.exit(0);
