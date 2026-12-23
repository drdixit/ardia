import net from "node:net";
import http from "node:http";
import { readFileSync } from "node:fs";
import { setTimeout as sleep } from "node:timers/promises";
import { waitForStart } from "../scripts/lib/control-start.mjs";
const page = readFileSync(new URL("./page.html", import.meta.url));
const server = http.createServer((_, r) => r.setHeader("content-type", "text/html").end(page)).listen(0, "127.0.0.1");
await new Promise((r) => server.on("listening", r));
let socket, seq = 1, buffer = "";
const waiting = new Map();
const connect = () => new Promise((resolve) => {
  const s = net.connect(process.argv[2]);
  s.on("error", () => resolve(false));
  s.on("connect", () => {
    socket = s;
    s.on("data", (d) => {
      buffer += d;
      for (let i; (i = buffer.indexOf("\n")) >= 0; buffer = buffer.slice(i + 1)) {
        const m = JSON.parse(buffer.slice(0, i));
        const w = waiting.get(m.id);
        if (w) waiting.delete(m.id), m.error ? w.no(Object.assign(new Error(JSON.stringify(m.error)), m.error)) : w.yes(m.result);
      }
    });
    resolve(true);
  });
});
const request = (method, params = {}) => new Promise((yes, no) => {
  const id = seq++;
  waiting.set(id, { yes, no });
  socket.write(JSON.stringify({ id, method, params }) + "\n");
});
await waitForStart({ connect, request, protocol: 4 });
const tab = await request("new_tab", { url: `http://127.0.0.1:${server.address().port}/` });
console.log("tab", JSON.stringify(tab));
const titles = async () => (await request("windows")).flatMap((w) => w.tabs.map((t) => t.title));
const until = Date.now() + 120_000;
let click = null;
for (let tries = 1; Date.now() < until; tries++) {
  click = await request("tabs.click", { tab: tab.tab, x: 300, y: 200, force: true }).catch((e) => ({ error: e.message }));
  await sleep(2000);
  if ((await titles()).includes("open")) { console.log(`open after ${tries} clicks`); break; }
}
console.log("click", JSON.stringify(click), "titles", JSON.stringify(await titles()));
await sleep(600000);
