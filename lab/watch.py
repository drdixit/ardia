import json, os, sys, time
out = open(sys.argv[1], "w", buffering=1)
hz = os.sysconf("SC_CLK_TCK")
settled, seen, main, passes, slowest = set(), {}, None, 0, 0


def read(pid, what):
    with open(f"/proc/{pid}/{what}", "rb") as f:
        return f.read()


def look(pid):
    try:
        exe = os.readlink(f"/proc/{pid}/exe")
    except OSError as problem:
        return ("no exe", type(problem).__name__, "", 0, 0)
    try:
        cmdline = read(pid, "cmdline")
        stat = read(pid, "stat").decode("latin1")
    except OSError:
        return ("gone between exe and cmdline", exe, "", 0, 0)
    rest = stat.rsplit(")", 1)[1].split()
    return (exe, cmdline.replace(b"\0", b" ").decode("latin1").strip(), rest[0], int(rest[1]), int(rest[19]))


def started_lately(started):
    return time.clock_gettime(time.CLOCK_BOOTTIME) - started / hz < 5


def say(**what):
    out.write(json.dumps(what) + "\n")


while True:
    began = time.monotonic()
    pids = [int(n) for n in os.listdir("/proc") if n.isdigit()]
    alive = set(pids)
    settled &= alive
    for pid in pids:
        if pid in settled or pid == os.getpid():
            continue
        exe, cmdline, state, ppid, started = look(pid)
        now = time.monotonic()
        ours = exe.endswith("/lib/ardia/ardia") and "--type=" not in cmdline
        if ours:
            row = seen.get(pid)
            if row is None:
                row = seen[pid] = {"pid": pid, "first": now, "ppid": ppid, "age_at_first_ms": round((time.clock_gettime(time.CLOCK_BOOTTIME) - started / hz) * 1000), "cmdlines": [], "states": []}
            row["last"] = now
            if cmdline not in row["cmdlines"]:
                row["cmdlines"].append(cmdline)
            if state not in row["states"]:
                row["states"].append(state)
        elif pid in seen:
            row = seen.pop(pid)
            say(**{**row, "became": [exe, cmdline[:200], state], "for_ms": round((row["last"] - row["first"]) * 1000, 1), "end": now})
            settled.add(pid)
        elif "--type=" in cmdline or (exe != "no exe" and not started_lately(started)):
            settled.add(pid)
    for pid in [p for p in seen if p not in alive]:
        row = seen.pop(pid)
        say(**{**row, "became": "gone", "for_ms": round((row["last"] - row["first"]) * 1000, 1), "end": time.monotonic()})
    passes += 1
    slowest = max(slowest, time.monotonic() - began)
    if passes % 5000 == 0:
        say(passes=passes, slowest_ms=round(slowest * 1000, 1), now=time.monotonic())
        slowest = 0
    time.sleep(0.0005)
