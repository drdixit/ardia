import { spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const [appDir, side] = process.argv.slice(2);
if (!appDir || !["before", "after"].includes(side)) throw new Error("usage: check.mjs <app folder | --fake> before|after");
const FAKE = appDir === "--fake";
const WIN = process.platform === "win32";
const repo = (path) => import(pathToFileURL(resolve("scripts", path)).href);
const { GpuiControl, gpuiSeedSession } = FAKE ? { gpuiSeedSession: () => ({}) } : await repo("benchmarks/desktop/gpui-driver.mjs");
if (!FAKE && WIN && process.env.GITHUB_ACTIONS !== "true") throw new Error("on Windows this runs only in a CI job");

async function until(what, test, timeoutMs = 30_000) {
  const end = Date.now() + timeoutMs;
  let last;
  while (Date.now() < end) {
    try {
      const found = await test();
      if (found) return found;
      last = undefined;
    } catch (error) {
      if (error.final) throw error;
      last = error.message;
    }
    await sleep(100);
  }
  throw new Error(`timed out: ${what}${last ? ` (${last})` : ""}`);
}

async function site() {
  const server = createServer((req, res) => {
    const name = /^\/([a-z0-9]+)$/.exec(req.url)?.[1] ?? "none";
    const asks = name.startsWith("asks") ? "<textarea id=t></textarea><script>onbeforeunload=(e)=>{if(t.value){e.preventDefault();return 'x'}}</script>" : "";
    res.setHeader("Content-Type", "text/html");
    res.end(`<!doctype html><title>${name}</title><h1>${name}</h1>${asks}`);
  });
  await new Promise((ready) => server.listen(0, "127.0.0.1", ready));
  return { at: (name) => `http://127.0.0.1:${server.address().port}/${name}`, close: () => server.close() };
}

async function freePort() {
  const probe = createServer();
  await new Promise((ready) => probe.listen(0, "127.0.0.1", ready));
  const { port } = probe.address();
  await new Promise((done) => probe.close(done));
  return port;
}

async function start(data) {
  if (FAKE) return (await import("./fake-app.mjs")).start(data, side);
  if (!existsSync(join(data, "session.json"))) {
    writeFileSync(join(data, "session.json"), JSON.stringify(gpuiSeedSession("about:blank", { shareTabsAcrossWindows: false, cliPrivateWindows: true, restoreSession: true })));
    writeFileSync(join(data, "onboarding.json"), JSON.stringify({ version: 1, completedAt: 1 }));
  }
  const port = await freePort();
  const said = join(data, "said.txt");
  const env = { ...process.env, ARDIA_BACKGROUND: "1", ARDIA_DATA_DIR: data, ARDIA_TEST_INPUT: "1" };
  let command = join(appDir, "Ardia.exe");
  let args = ["--no-onboarding"];
  if (WIN) env.ARDIA_REMOTE_DEBUGGING_PORT = String(port);
  else {
    const home = join(data, "home");
    mkdirSync(home, { recursive: true, mode: 0o700 });
    Object.assign(env, { HOME: home, XDG_CONFIG_HOME: join(home, ".config"), XDG_DATA_HOME: join(home, ".local/share"), XDG_CACHE_HOME: join(home, ".cache"), XDG_STATE_HOME: join(home, ".local/state") });
    command = join(appDir, "bin/ardia");
    args = ["--no-onboarding", `--ozone-platform=${process.env.WAYLAND_DISPLAY ? "wayland" : "x11"}`, "--password-store=basic", "--no-sandbox", `--remote-debugging-port=${port}`];
  }
  const child = spawn(command, args, { cwd: appDir, env, detached: !WIN, stdio: ["ignore", "ignore", openSync(said, "a")] });
  let exited = null;
  child.on("exit", (code, signal) => (exited = `code ${code}, signal ${signal}`));
  child.on("error", (error) => (exited = error.message));
  const kill = () => {
    try {
      if (WIN) spawnSync("taskkill", ["/F", "/T", "/PID", String(child.pid)], { stdio: "ignore" });
      else process.kill(-child.pid, "SIGKILL");
    } catch {}
  };
  const alive = () => {
    if (exited) throw Object.assign(new Error(`Ardia exited (${exited})`), { final: true });
  };
  try {
    let control;
    if (WIN) {
      const { windowsPipes } = await repo("verify-packaged-features.mjs");
      control = await until("Ardia opened no control pipe", async () => {
        alive();
        for (const path of windowsPipes(data, readdirSync("\\\\.\\pipe\\"))) {
          const one = Object.assign(new GpuiControl(data), { path });
          const hello = await one.connect().then(() => one.call("hello", { protocol: 4, caller: { name: "native-bench" } }, 5000)).catch(() => null);
          if (hello?.result) return one;
          one.close();
        }
        return null;
      }, 90_000);
    } else control = await GpuiControl.open(data, { alive: () => !exited, timeoutMs: 90_000 });
    await until("Ardia has no window", async () => (alive(), (await control.must("status", {}, 5000)).windows > 0), 90_000);
    return {
      control,
      port,
      async quit() {
        await control.call("quit", undefined, 5000);
        control.close();
        for (let i = 0; i < 80 && !exited; i += 1) await sleep(250);
        if (!exited) {
          console.log("NOTE  Ardia still ran 20 s after quit and was stopped");
          kill();
          await sleep(1000);
        }
      },
      kill,
    };
  } catch (error) {
    console.log(existsSync(said) ? readFileSync(said, "utf8").split("\n").slice(-30).join("\n") : "Ardia said nothing");
    kill();
    throw error;
  }
}

const pages = await site();
const data = FAKE ? "fake" : mkdtempSync(join(realpathSync.native(process.env.RUNNER_TEMP ?? tmpdir()), "ch-"));
let app = await start(data);
const call = (method, params) => app.control.must(method, params, 30_000);
const row = (tab) => call("tabs.get", { tab });
const nameOf = (url) => url.split("/").at(-1);
const at = (tab, name) => until(`${tab} never showed ${name}`, async () => {
  const now = await row(tab);
  return !now.loading && nameOf(now.url) === name && now;
});
const visit = async (names, window) => {
  const { tab } = await call("new_tab", { url: pages.at(names[0]), ...(window ? { window } : {}) });
  await at(tab, names[0]);
  for (const name of names.slice(1)) {
    await call("tabs.navigate", { tab, url: pages.at(name) });
    await at(tab, name);
  }
  return tab;
};
const step = async (tab, way) => {
  const from = nameOf((await row(tab)).url);
  await call(way, { tab });
  return nameOf((await until(`${way} did nothing on ${from}`, async () => {
    const now = await row(tab);
    return !now.loading && nameOf(now.url) !== from && now;
  })).url);
};
const history = async (tab) => {
  await until(`${tab} never settled`, async () => !(await row(tab)).loading);
  await sleep(700);
  const here = nameOf((await row(tab)).url);
  const names = [here];
  let place = 0;
  while ((await row(tab)).canGoBack) {
    names.unshift(await step(tab, "tabs.back"));
    if ((place += 1) > 40) throw new Error("Back never ends");
  }
  for (let i = 0; i < place; i += 1) await step(tab, "tabs.forward");
  for (let i = 0; (await row(tab)).canGoForward; i += 1) {
    names.push(await step(tab, "tabs.forward"));
    if (i > 40) throw new Error("Forward never ends");
  }
  return `${names.join(" ")} @${place}`;
};
const ids = async () => new Set((await call("tabs.list", {})).map((tab) => tab.id));
const gone = (tab) => until(`${tab} never closed`, async () => !(await ids()).has(tab));
const reopen = async (kind, name) => {
  const entry = (await call("closed.list", {}))[0];
  if (entry?.kind !== kind) throw new Error(`the newest closed entry is ${entry?.kind}, not a ${kind}`);
  const had = await ids();
  await call("closed.restore", { id: entry.id });
  return until(`nothing reopened with ${name}`, async () => (await call("tabs.list", {})).find((tab) => !had.has(tab.id) && nameOf(tab.url) === name)?.id);
};
const close = async (tab) => (await call("close_tab", { tab }), gone(tab));

const results = [];
const record = (name, wanted, got, how) => {
  const lost = got === `${wanted.split(" ")[Number(wanted.split("@")[1])]} @0` && got !== wanted;
  const good = how === "always" ? got === wanted : side === "after" ? got === wanted : lost;
  results.push(good);
  console.log(`${good ? "OK    " : "WRONG "} ${name.padEnd(28)} had ${wanted} | came back with ${got}${side === "before" && how !== "always" ? (lost ? " (the bug)" : " (NO BUG SEEN)") : ""}`);
};
const notRun = [];
const only = process.env.CASES?.split(",");
const scene = async (name, body) => {
  if (only && !only.includes(name)) return;
  try {
    await body((wanted, got, how) => record(name, wanted, got, how));
  } catch (error) {
    results.push(false);
    console.log(`WRONG  ${name.padEnd(28)} ${error.message}`);
  }
};

await scene("last-page", async (say) => {
  const tab = await visit(["a1", "a2", "a3"]);
  const wanted = await history(tab);
  if (wanted !== "a1 a2 a3 @2") throw new Error(`the test read ${wanted} before closing, so it can't be trusted`);
  await close(tab);
  say(wanted, await history(await reopen("tab", "a3")));
});
await scene("middle", async (say) => {
  const tab = await visit(["b1", "b2", "b3"]);
  await step(tab, "tabs.back");
  const wanted = "b1 b2 b3 @1";
  await close(tab);
  say(wanted, await history(await reopen("tab", "b2")));
});
await scene("first-page", async (say) => {
  const tab = await visit(["c1", "c2", "c3"]);
  await step(tab, "tabs.back");
  await step(tab, "tabs.back");
  await close(tab);
  say("c1 c2 c3 @0", await history(await reopen("tab", "c1")));
});
await scene("window", async (say) => {
  const { id } = await call("windows.create", { url: pages.at("d0") });
  await visit(["d1", "d2", "d3"], id);
  const lists = await call("tabs.list", { window: id });
  await call("windows.close", { window: id });
  for (const tab of lists) await gone(tab.id);
  say("d1 d2 d3 @2", await history(await reopen("window", "d3")));
});
await scene("closed-twice", async (say) => {
  const tab = await visit(["e1", "e2", "e3"]);
  await close(tab);
  const again = await reopen("tab", "e3");
  await until("the reopened page never settled", async () => !(await row(again)).loading);
  await sleep(700);
  await close(again);
  say("e1 e2 e3 @2", await history(await reopen("tab", "e3")));
});
await scene("asks-before-leaving", async (say) => {
  if (FAKE) return notRun.push("asks-before-leaving (needs a real page)");
  const { devtools } = await repo("lib/instance.mjs");
  const tab = await visit(["f1", "f2", "asks3"]);
  const list = await (await fetch(`http://127.0.0.1:${app.port}/json/list`)).json();
  const page = await devtools(list.find((one) => one.url === pages.at("asks3")), { connectTimeout: 10_000 });
  try {
    await page.send("Page.enable", {}, { timeout: 10_000 });
    await page.send("Runtime.evaluate", { expression: "t.value='unsaved'", userGesture: true }, { timeout: 10_000 });
    await call("activate_tab", { tab });
    const answer = async (accept) => {
      await call("close_tab", { tab });
      for (let i = 0; i < 40 && (await ids()).has(tab); i += 1) {
        const answered = await page.send("Page.handleJavaScriptDialog", { accept }, { timeout: 5000 }).then(() => true, () => false);
        if (answered) return true;
        await sleep(100);
      }
      return false;
    };
    const closedBefore = JSON.stringify((await call("closed.list", {}))[0]);
    if (await answer(false)) {
      await sleep(1500);
      if (!(await ids()).has(tab)) throw new Error("Stay closed the tab");
      if (JSON.stringify((await call("closed.list", {}))[0]) !== closedBefore) throw new Error("Stay left an entry in Recently Closed");
      if (!(await answer(true))) throw new Error("the second close asked nothing");
    } else console.log("NOTE  asks-before-leaving: this build closed the tab without asking (#14598)");
  } finally {
    page.close();
  }
  await gone(tab);
  say("f1 f2 asks3 @2", await history(await reopen("tab", "asks3")));
});
await scene("private-window", async (say) => {
  const made = await app.control.call("windows.create", { private: true, url: pages.at("p1") }, 30_000);
  if (made.error) return notRun.push(`private-window (${made.error.message})`);
  const window = made.result.id;
  const tab = await visit(["p1", "p2", "p3"], window);
  const before = JSON.stringify(await call("closed.list", {}));
  await call("close_tab", { tab });
  await sleep(1500);
  const after = await call("closed.list", {});
  say("nothing kept", JSON.stringify(after) === before && !JSON.stringify(after).includes("/p3") ? "nothing kept" : "a private page in Recently Closed", "always");
  await app.control.call("windows.close", { window }, 30_000);
});
await scene("shared-still-picture", async (say) => {
  await call("settings.set", { values: { shareTabsAcrossWindows: true } });
  const { id: second } = await call("windows.create", { url: pages.at("g0") });
  const first = (await call("windows", {})).find((one) => one.id !== second && one.kind === "normal").id;
  const live = await visit(["g1", "g2", "g3"], first);
  const copy = await until("the second window lists no copy", async () => (await call("tabs.list", { window: second })).find((tab) => nameOf(tab.url) === "g3" && tab.id !== live)?.id);
  await call("activate_tab", { tab: copy });
  await sleep(1500);
  const inFirst = await until("the first window has no copy", async () => (await call("tabs.list", { window: first })).find((tab) => nameOf(tab.url) === "g3"));
  if (inFirst.page !== "frozen") throw new Error(`the first window's copy is ${inFirst.page}, not a still picture`);
  await close(inFirst.id);
  say("g1 g2 g3 @2", await history(await reopen("tab", "g3")));
  await call("settings.set", { values: { shareTabsAcrossWindows: false } });
});
await scene("after-a-restart", async (say) => {
  const tab = await visit(["h1", "h2", "h3"]);
  await close(tab);
  await app.quit();
  app = await start(data);
  say("h1 h2 h3 @2", await history(await reopen("tab", "h3")));
});

await app.quit();
pages.close();
if (!FAKE) rmSync(data, { recursive: true, force: true, maxRetries: 10, retryDelay: 300 });
for (const one of notRun) console.log(`NOT RUN ${one}`);
console.log(`${results.filter(Boolean).length} of ${results.length} as expected ${side}${notRun.length ? `, ${notRun.length} not run` : ""}`);
process.exit(results.length > 0 && results.every(Boolean) ? 0 : 1);
