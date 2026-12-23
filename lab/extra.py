import json, os, pathlib, signal, subprocess, sys, time
source = pathlib.Path(__file__).with_name("saves.py").read_text().split("\nfor turn in range(1, TRIES + 1):")[0]
exec(compile(source, "saves.py", "exec"))
TERM = 1 << (signal.SIGTERM - 1)


def gone(pid, limit=25):
    began = time.monotonic()
    while alive(pid) and time.monotonic() - began < limit:
        time.sleep(0.01)
    return round(time.monotonic() - began, 2) if not alive(pid) else None


def fresh(name):
    data = HOME / f"x-{name}"
    data.mkdir(mode=0o700)
    (data / "session.json").write_text(json.dumps(session()))
    (data / "telemetry.json").write_text(json.dumps({"version": 2, "sharing": False, "installId": "99999999-2222-4333-8444-555555555555", "decidedAt": 1, "askDoneAt": 1, "epoch": "q", "crashCursor": 1}))
    log = HOME / f"{data.name}.log"
    log.touch()
    return data, log


def open_state(data):
    return json.loads((data / "telemetry.json").read_text()).get("sessionOpen")


def pages(data):
    text = (data / "session.json").read_text()
    return "".join(p for p in "abcde" if f"{SITE}{p}.html" in text)


def family(pid):
    parents = {}
    for entry in pathlib.Path("/proc").iterdir():
        if entry.name.isdigit():
            try:
                parents.setdefault(int((entry / "stat").read_text().rsplit(")", 1)[1].split()[1]), []).append(int(entry.name))
            except OSError:
                pass
    todo, found = [pid], []
    while todo:
        one = todo.pop()
        found.append(one)
        todo += parents.get(one, [])
    return found


def children():
    data, log = fresh("children")
    control, pid = start(data, log)
    control("new_tab", url=f"{SITE}a.html")
    time.sleep(6)
    for one in family(pid):
        try:
            status = dict(l.split(":\t", 1) for l in pathlib.Path(f"/proc/{one}/status").read_text().splitlines() if ":\t" in l)
            command = pathlib.Path(f"/proc/{one}/cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace")
        except OSError:
            continue
        kind = re.search(r"--(?:utility-sub-)?type=([\w.\-]+)", command)
        print("CHILD", json.dumps({"main": one == pid, "name": status["Name"], "type": kind.group(1) if kind else command[:60], "blocked": bool(int(status["SigBlk"], 16) & TERM), "caught": bool(int(status["SigCgt"], 16) & TERM), "ignored": bool(int(status["SigIgn"], 16) & TERM)}), flush=True)
    os.killpg(os.getpgid(pid), signal.SIGKILL)
    time.sleep(1)


def early():
    data, log = fresh("early")
    control, pid = start(data, log)
    for page in "abc":
        control("new_tab", url=f"{SITE}{page}.html")
        time.sleep(0.5)
    time.sleep(3)
    keys("key", "ctrl+shift+q")
    print("EARLY first quit", gone(pid), pages(data), flush=True)
    for wait in (0.05, 0.15, 0.3, 0.45, 0.6, 0.8, 1.0, 1.3, 1.6, 2.0, 2.5, 3.0):
        env = dict(os.environ, ARDIA_DATA_DIR=str(data), ARDIA_TEST_TELEMETRY_ENDPOINT="http://127.0.0.1:9/x", DISPLAY=":77")
        proc = subprocess.Popen([APP, "--no-onboarding", "--password-store=basic"], env=env, stdout=open(log, "ab"), stderr=subprocess.STDOUT, start_new_session=True)
        time.sleep(wait)
        proc.send_signal(signal.SIGTERM)
        began = time.monotonic()
        try:
            code = proc.wait(12)
        except subprocess.TimeoutExpired:
            code = "still running"
            os.killpg(proc.pid, signal.SIGKILL)
        print("EARLY", json.dumps({"after_s": wait, "ended_s": round(time.monotonic() - began, 2), "code": code, "tabs_on_disk": pages(data), "session_open": open_state(data)}), flush=True)
        time.sleep(0.7)


def during_quit():
    for turn, wait in enumerate((0.0, 0.02, 0.05, 0.1, 0.2)):
        data, log = fresh(f"quit{turn}")
        control, pid = start(data, log)
        control("new_tab", url=f"{SITE}a.html")
        time.sleep(4)
        control("new_tab", url=f"{SITE}e.html")
        keys("key", "ctrl+shift+q")
        time.sleep(wait)
        os.kill(pid, signal.SIGTERM)
        print("DURING", json.dumps({"after_quit_s": wait, "ended_s": gone(pid), "tabs_on_disk": pages(data), "session_open": open_state(data)}), flush=True)
        time.sleep(1)


def twice():
    for gap in (0.0, 0.01, 0.05):
        data, log = fresh(f"twice{gap}")
        control, pid = start(data, log)
        control("new_tab", url=f"{SITE}a.html")
        time.sleep(4)
        control("new_tab", url=f"{SITE}e.html")
        os.kill(pid, signal.SIGTERM)
        time.sleep(gap)
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        print("TWICE", json.dumps({"gap_s": gap, "ended_s": gone(pid), "tabs_on_disk": pages(data), "session_open": open_state(data)}), flush=True)
        time.sleep(1)


for part in (children, early, during_quit, twice):
    try:
        part()
    except Exception as problem:
        print("PROBLEM", part.__name__, repr(problem)[:600], flush=True)
        subprocess.run(["pkill", "-9", "-x", "ardia"])
