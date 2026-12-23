import { chmodSync, closeSync, existsSync, openSync, readFileSync, readSync, readdirSync, readlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

export function withPicker(launcher, scratch) {
  const file = join(scratch, "launch-with-picker");
  const picker = fileURLToPath(new URL("./picker.py", import.meta.url));
  writeFileSync(file, `#!/bin/bash\n/usr/bin/python3 -I '${picker}' '${join(scratch, "exported.csv")}' >'${join(scratch, "picker.log")}' 2>&1 &\nfor n in $(seq 1 60); do grep -q ready '${join(scratch, "picker.log")}' && break; sleep 0.1; done\nexec '${launcher}' "$@"\n`);
  chmodSync(file, 0o755);
  return file;
}

export function holds(file) {
  const seen = [];
  let at = 0, rest = "";
  const take = (line) => {
    const found = /[/:](\d{2})(\d{2})(\d{2})\.(\d{3})\d*:[A-Z]+\d*:[^\]]*profile_manager\.cc:\d+\]\s*(.*)$/.exec(line);
    if (!found) return;
    const day = new Date();
    day.setHours(Number(found[1]), Number(found[2]), Number(found[3]), Number(found[4]));
    const text = found[5];
    const kind = /^AddKeepAlive/.test(text) ? (/too late/.test(text) ? "too late" : "hold added") : /^RemoveKeepAlive/.test(text) ? "hold removed" : /^ClearFirstBrowserWindowKeepAlive/.test(text) ? "first-window hold cleared" : /^Unloading profile/.test(text) ? "UNLOADING" : null;
    if (!kind) return;
    const origin = /^(?:Add|Remove)KeepAlive\([^,]*,\s*([^)]+)\)/.exec(text)?.[1] ?? null;
    const who = /^[A-Za-z]+\(([^,)]*)/.exec(text)?.[1] ?? /^Unloading profile (.*)$/.exec(text)?.[1] ?? "";
    const left = /keep_alives=(.*)$/.exec(text)?.[1]?.trim() ?? null;
    seen.push({ at: day.getTime(), kind, origin, who: who.trim(), left });
  };
  return {
    seen,
    read() {
      if (!existsSync(file)) return seen;
      const from = openSync(file, "r");
      try {
        const part = Buffer.alloc(1 << 16);
        for (let got; (got = readSync(from, part, 0, part.length, at)) > 0;) {
          at += got;
          rest += part.toString("latin1", 0, got);
          const lines = rest.split("\n");
          rest = lines.pop();
          lines.forEach(take);
        }
      } finally {
        closeSync(from);
      }
      return seen;
    },
  };
}

export function loadedIn(data) {
  let pid = null;
  const files = (one) => readdirSync(`/proc/${one}/fd`).map((fd) => { try { return readlinkSync(`/proc/${one}/fd/${fd}`); } catch { return ""; } });
  const find = () => readdirSync("/proc").filter((n) => /^\d+$/.test(n)).find((one) => {
    try {
      const line = readFileSync(`/proc/${one}/cmdline`, "utf8");
      return line.includes("profile_manager=1") && !line.includes("--type=") && files(one).some((path) => path.startsWith(data));
    } catch { return false; }
  });
  return () => {
    try {
      pid ??= find() ?? null;
      return pid ? files(pid).some((path) => path.startsWith(data) && path.endsWith("/Default/Login Data")) : null;
    } catch { pid = null; return null; }
  };
}
