import { randomBytes } from "node:crypto";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { holds, loadedIn } from "./watch.mjs";

const [app, where, name] = process.argv.slice(2);
const out = resolve(where);
const { filledPassword, isField, loginSite, openEntry, openOnLinux, saveLogin, scrubber, settingsOf, until, whichPassword } = await import("./core.mjs");
const plan = (process.env.PLAN ?? "").split(",").filter(Boolean).map((one) => one.split(":"));
const UNLOAD_WAIT = Number(process.env.UNLOAD_WAIT ?? 120_000);
const ended = Date.now() + Number(process.env.CHECK_SECONDS ?? 1500) * 1000;
const secret = () => randomBytes(8).toString("hex");
const hidden = new Set([process.env.ARDIA_LOGIN_PASSWORD]);
const forms = () => [...hidden].filter(Boolean).flatMap((one) => [one, Buffer.from(one).toString("hex"), Buffer.from(one).toString("base64").replace(/=+$/, "")]);
const scrub = (text) => scrubber(forms())(text);
const say = (line) => console.log(scrub(line));
const rows = [];
const MESSAGE = /Saved to|Delete the file once|Couldn.t write the file|already running/;

async function once(order, what, n, { debug = false } = {}) {
  const row = { order, what, n, debug, marks: [], questions: 0 };
  rows.push(row);
  const began = Date.now();
  const mark = (text, at = Date.now()) => row.marks.push([at, text]);
  const known = { username: `user${secret()}`, passwords: { old: `old${secret()}`, new: `new${secret()}` } };
  for (const one of [known.username, ...Object.values(known.passwords)]) hidden.add(one);
  const scratch = mkdtempSync(join(tmpdir(), "pe-"));
  writeFileSync(join(scratch, "word"), secret(), { mode: 0o600 });
  const site = await loginSite(known);
  const host = site.origin.replace("http://", "");
  let real = null;
  let watching = true, watch = null, log = null;
  try {
    real = await openOnLinux(app, `${site.origin}/form`, { scratch, name: "save", debug: true });
    await saveLogin(real.port, site.origin, known);
    await sleep(500);
    await real.close();
    real = await openOnLinux(app, `${site.origin}/form`, { scratch, name: "try", debug });
    log = holds(real.file);
    const isLoaded = loadedIn(real.data);
    let loaded = null;
    watch = (async () => {
      while (watching) {
        log.read();
        const now = isLoaded();
        if (now !== null && now !== loaded) { mark(now ? "login file opened" : "login file closed"); loaded = now; }
        await sleep(60);
      }
    })();
    const main = () => (log.seen.some((one) => one.who === "Default") ? "Default" : (log.seen[0]?.who ?? ""));
    const mine = () => log.read().filter((one) => one.who === main());
    const unloads = () => mine().filter((one) => one.kind === "UNLOADING");
    const left = () => mine().filter((one) => one.left !== null).at(-1)?.left ?? "";
    let hold = false;
    const answered = new Set();
    const gate = async () => {
      const id = real.question();
      if (!id || answered.has(id)) return;
      answered.add(id);
      row.questions += 1;
      const asked = Date.now();
      mark("question opens", asked);
      row.heldAtQuestion = left();
      row.unloadsBeforeQuestion = unloads().length;
      if (hold) {
        hold = false;
        row.pageAtQuestion = /(^|[^t])BrowserWindow/.test(row.heldAtQuestion);
        const gone = await until("nothing", () => !/(^|[^t])BrowserWindow/.test(left()), { timeoutMs: 60_000, everyMs: 50 }).catch(() => null);
        row.pageGone = Boolean(gone);
        if (gone) mark("helper page gone (last browser window hold removed)", mine().filter((one) => one.kind === "hold removed").at(-1)?.at);
        await sleep(1_500);
        if (real.question() !== id) throw new Error("the question closed before it was answered");
      }
      row.heldBeforeAnswer = left();
      await real.unlock();
      await until("the question stayed open after the password", () => real.question() !== id, { timeoutMs: 15_000, everyMs: 20 });
      row.answeredAt = Date.now();
      mark("answer accepted", row.answeredAt);
    };
    const settings = settingsOf({ ...real, unlock: gate });
    const within = (ms, read) => until("nothing", read, { timeoutMs: ms, everyMs: 150, between: gate }).catch((error) => (/^nothing within/.test(error.message) ? null : Promise.reject(error)));
    const texts = () => real.tree().windows.filter((one) => /settings/i.test(one.title)).flatMap((one) => one.nodes).flatMap((node) => [node.label, node.title, node.value]).filter((one) => /couldn.t|didn.t|try again|failed|error|not open/i.test(one ?? "")).slice(0, 3);
    const isRow = (node) => node.name.startsWith(host) && !isField(node);
    const onScreen = () => {
      const file = join(scratch, "message.png"), part = join(scratch, "message-part.png");
      try {
        const button = settings.controls().find((node) => node.name === "Export CSV…"), at = real.settingsAt();
        if (!button || !at) return "";
        real.picture(file);
        spawnSync("convert", [file, "-crop", `450x64+${Math.max(0, Math.round(at.x + button.x - 520))}+${Math.max(0, Math.round(at.y + button.y - 32))}`, "+repage", "-colorspace", "Gray", "-resize", "400%", "-normalize", part], { timeout: 30_000 });
        return (spawnSync("tesseract", [part, "-", "--psm", "6"], { encoding: "utf8", timeout: 30_000 }).stdout ?? "").replace(/\s+/g, " ");
      } finally { rmSync(file, { force: true }); rmSync(part, { force: true }); }
    };
    const onlyNewTab = async () => {
      const old = (await real.control.must("tabs.list")).map((tab) => tab.id);
      await real.control.must("new_tab", {});
      await until("the New Tab page didn't open", async () => !old.includes((await real.control.must("status")).activeTab), { timeoutMs: 10_000 });
      for (const tab of old) {
        if (!(await real.control.must("tabs.list")).some((one) => one.id === tab)) continue;
        await real.control.must("close_tab", { tab }).catch((error) => { if (!/no such tab/.test(error.message)) throw error; });
      }
      if ((await real.control.must("tabs.list")).some((tab) => /^https?:/.test(tab.url ?? ""))) throw new Error("a web page is still open");
    };
    const openPasswords = async () => { await real.control.must("open_url", { url: "ardia://settings/passwords" }); };
    const act = async () => {
      const before = row.questions;
      const done = {};
      if (what === "export") {
        const file = join(scratch, "exported.csv");
        rmSync(file, { force: true });
        await openPasswords();
        const button = await settings.named("Export CSV…");
        mark("request: Export CSV…");
        await settings.click(button);
        await within(20_000, () => row.questions > before);
        if (row.questions === before) return { saw: "nothing", detail: "Export asked no question" };
        let message = null;
        await within(12_000, () => { message = MESSAGE.exec(onScreen())?.[0] ?? null; return message; });
        const content = existsSync(file) ? readFileSync(file, "utf8") : null;
        rmSync(file, { force: true });
        const complete = content !== null && content.includes(known.username) && (content.includes(known.passwords.old) || content.includes(known.passwords.new));
        const good = complete && /Saved to|Delete the file/.test(message ?? "");
        return { saw: good ? "right" : message && !/Saved to|Delete the file/.test(message) ? `message: ${message}` : complete ? "file complete, no message" : "nothing", detail: `file ${content === null ? "missing" : complete ? "complete" : "incomplete"}, message ${message ? "yes" : "none"}` };
      }
      await openPasswords();
      const first = await settings.find("saved login or Unlock button", (node) => node.name === "Unlock" || isRow(node));
      if (first.name === "Unlock") {
        mark("request: Unlock");
        await settings.click(first);
        await within(20_000, () => row.questions > before || settings.controls().some(isRow));
      } else done.wasOpen = true;
      const listed = await within(12_000, () => settings.controls().find(isRow));
      if (!listed) return { saw: "nothing", detail: `${row.questions > before ? "" : "no question came, "}${settings.controls().some((node) => node.name === "Unlock") ? "the list stayed locked, with the Unlock button" : "no list and no Unlock button"}; texts: ${texts().join(" / ") || "none"}` };
      done.list = row.answeredAt ? Date.now() - row.answeredAt : null;
      mark("list shown");
      await settings.click(listed);
      await settings.named("Done");
      let which = null;
      for (let turn = 0; turn < 3 && !which; turn += 1) {
        const show = await within(4_000, () => settings.controls().find((node) => node.name === "Show Password"));
        if (show) { mark("request: Show Password"); await settings.click(show); }
        if (!(await within(3_000, () => settings.controls().some((node) => node.name === "Hide Password")))) continue;
        await settings.press("Edit");
        which = whichPassword((await settings.field("Password")).value, known.passwords);
      }
      if (!which) return { saw: "nothing", detail: `the list opened, but the password never came; texts: ${texts().join(" / ") || "none"}` };
      if (what === "show") {
        mark("password shown");
        await settings.press("Cancel");
        return { saw: which === "the old password" ? "right" : `wrong: ${which}`, detail: `the list opened ${done.list} ms after the answer` };
      }
      await settings.click(await settings.field("Password"));
      await settings.send({ type: "key", key: "ctrl-a" }, { type: "text", text: known.passwords.new });
      await sleep(400);
      const asked = row.questions;
      mark("request: Save");
      await settings.press("Save");
      const closed = await within(30_000, () => (!settings.controls().some((node) => node.name === "Save") ? "closed" : texts().length ? "message" : null));
      row.askedOnSave = row.questions - asked;
      mark(closed === "closed" ? "editor closed" : "editor still open");
      return { saw: closed === "closed" ? "editor closed" : closed === "message" ? `message: ${texts().join(" / ")}` : "nothing", detail: `Save asked ${row.askedOnSave ? "a question" : "nothing"}` };
    };

    await until("the page didn't load", async () => (await real.control.must("tabs.list")).some((tab) => (tab.url ?? "").startsWith(site.origin) && tab.loading !== true), { timeoutMs: 30_000 });
    await sleep(1_500);
    row.lines = log.read().length;
    await onlyNewTab();
    mark("only New Tab left");
    if (order === "B") hold = true;
    else {
      const seen = await until("nothing", () => unloads().length > 0, { timeoutMs: UNLOAD_WAIT, everyMs: 50 }).catch(() => null);
      row.unloadFirst = Boolean(seen);
      await sleep(1_000);
    }
    if (what === "look") {
      await sleep(Number(process.env.LOOK_MS ?? 5_000));
      row.saw = unloads().length ? "unloaded" : "stayed loaded";
    } else {
      const result = await act();
      Object.assign(row, result);
      row.good = result.saw === "right" || result.saw === "editor closed";
      await sleep(2_000);
      if (!row.good && !real.ended()) {
        const still = settings.controls().some((node) => node.name === "Done" || node.name === "Cancel");
        if (still) await settings.press(settings.controls().some((node) => node.name === "Cancel") ? "Cancel" : "Done").catch(() => {});
        hold = false;
        await real.control.must("new_tab", { url: `${site.origin}/form?again` });
        await sleep(3_000);
        mark("second attempt, with an ordinary page open");
        row.again = await act().catch((error) => ({ saw: `not run: ${error.message.slice(0, 120)}` }));
      }
      const list = await real.control.must("passwords.list").catch(() => null);
      row.listed = list ? list.some((login) => login.origin === site.origin && login.username === known.username) : null;
    }
    log.read();
    row.unloads = unloads().map((one) => one.at);
    row.cleared = mine().some((one) => one.kind === "first-window hold cleared");
    row.profile = mine();
    row.others = log.seen.filter((one) => one.who !== main() && one.kind === "UNLOADING").length;
    if (real.ended()) row.crashed = true;
  } catch (error) {
    row.error = scrub(error.message).slice(0, 300);
    if (real?.ended()) row.error = `Ardia ended by itself: ${row.error}`;
  } finally {
    watching = false;
    await watch?.catch(() => {});
    if (log && !row.profile) row.profile = log.read().slice();
    await real?.close().catch(() => {});
  }
  if (what === "change" && !row.error) {
    row.stored = null;
    for (let turn = 0; turn < 2 && !/^the /.test(row.stored ?? ""); turn += 1) {
      let check = null;
      try {
        check = await openOnLinux(app, `${site.origin}/form`, { scratch, name: `check-${turn}`, debug: true });
        row.stored = await filledPassword({ ...check, unlock: () => {} }, site.origin, site.sent).catch((error) => `not read: ${error.message.slice(0, 100)}`);
        const list = await check.control.must("passwords.list").catch(() => null);
        row.listedAfter = list ? list.some((login) => login.origin === site.origin && login.username === known.username) : null;
      } catch (error) { row.stored = `not read: ${error.message.slice(0, 100)}`; } finally { await check?.close().catch(() => {}); }
    }
    row.good = row.good && row.stored === "the new password";
  }
  site.server.closeAllConnections();
  site.server.close();
  rmSync(scratch, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  const zero = row.marks.find(([, text]) => /^request/.test(text))?.[0] ?? row.marks[0]?.[0] ?? began;
  const at = (ms) => `${((ms - zero) / 1000).toFixed(2)} s`;
  const yes = (value) => (value === true ? "yes" : value === false ? "no" : "?");
  const near = (row.unloads ?? []);
  const answer = row.answeredAt;
  const back = near.length ? [...(row.profile ?? []).filter((one) => one.at > near[0] && one.kind !== "UNLOADING").map((one) => one.at), ...row.marks.filter(([when, text]) => when > near[0] && text === "login file opened").map(([when]) => when)].sort((a, b) => a - b)[0] : null;
  const cause = back ? row.marks.filter(([when, text]) => when <= back && !/login file/.test(text)).at(-1)?.[1] : null;
  row.unloadText = near.length ? near.map((one) => `${at(one)} from the request${answer ? `, ${one < answer ? `${((answer - one) / 1000).toFixed(2)} s before` : `${((one - answer) / 1000).toFixed(2)} s after`} the answer` : ""}`).join(" and ") : "UNLOAD NOT SEEN";
  say(`TRY | ${name} | order ${order} | ${what} | ${n}${debug ? " | WITH the debugging port" : ""} | ${row.error ? `NOT RUN: ${row.error}` : `person sees: ${row.saw}`} | ${row.detail ?? "-"} | unloading: ${row.unloadText} | first-window hold cleared: ${yes(row.cleared)}${order === "B" ? ` | helper page there at the question: ${yes(row.pageAtQuestion)}, gone before the answer: ${yes(row.pageGone)}` : ""} | held at the question: ${row.heldAtQuestion ?? "-"}, before the answer: ${row.heldBeforeAnswer ?? "-"} | loaded again: ${back ? `${at(back)}, last thing before it: ${cause ?? "?"}` : "-"}${what === "change" ? ` | stored: ${row.stored ?? "?"}, listed after a restart: ${yes(row.listedAfter)}` : ""} | login listed: ${yes(row.listed)}${row.again ? ` | second attempt with a page open: ${row.again.saw}` : ""} | profile_manager lines ${row.profile?.length ?? 0} | ${Math.round((Date.now() - began) / 1000)} s`);
  const story = [...row.marks.map(([when, text]) => [when, text]), ...(row.profile ?? []).map((one) => [one.at, `${one.kind}${one.origin ? ` ${one.origin}` : ""}${one.left !== null ? ` -> ${one.left}` : ""}`])].sort((a, b) => a[0] - b[0]);
  if (n <= Number(process.env.STORIES ?? 2) || (!row.good && what !== "look")) say(`STORY | ${name} | order ${order} | ${what} | ${n} | ${story.map(([when, text]) => `${at(when)} ${text}`).join("; ").slice(0, 5000)}`);
}

mkdirSync(out, { recursive: true });
let longest = 0;
for (const [order, what, count, port] of plan) for (let n = 1; n <= Number(count); n += 1) {
  const from = Date.now();
  if (from + longest > ended) rows.push({ order, what, n, error: "no time left" });
  else await once(order, what, n, { debug: port === "port" });
  longest = Math.max(longest, Date.now() - from);
}
for (const [order, what, , port] of plan) {
  const mine = rows.filter((row) => row.order === order && row.what === what && Boolean(row.debug) === (port === "port")), ran = mine.filter((row) => !row.error);
  const split = (list) => [...new Set(list.map((row) => row.saw + (what === "change" ? `, stored ${row.stored}` : "")))].map((saw) => `${saw} ${list.filter((row) => row.saw + (what === "change" ? `, stored ${row.stored}` : "") === saw).length}`).join("; ") || "-";
  const seen = ran.filter((row) => row.unloads?.length), without = ran.filter((row) => !row.unloads?.length);
  say(`COUNT | ${name} | order ${order} | ${what}${port === "port" ? " | WITH the debugging port" : ""} | real unload seen in ${seen.length} of ${ran.length}: ${split(seen)} | UNLOAD NOT SEEN in ${without.length}: ${split(without)}${mine.length > ran.length ? ` | not run ${mine.length - ran.length}: ${mine.find((row) => row.error).error}` : ""}`);
}
writeFileSync(join(out, `${name}.json`), scrub(JSON.stringify(rows, null, 1)));
const bytes = readFileSync(join(out, `${name}.json`), "utf8");
if (forms().some((one) => bytes.includes(one))) { rmSync(join(out, `${name}.json`)); say("a result file held a password and was deleted"); }
say(`VERDICT ${name} | ${rows.some((row) => row.error) ? "NOT RUN in part" : "complete"}`);
