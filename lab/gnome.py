import json, os, pathlib, pwd, re, socket, struct, subprocess, sys, time
side, turn = sys.argv[1:3]
how = sys.argv[3] if len(sys.argv) > 3 else ""
slow, shot, back = how == "slow", how == "shot", how == "back"
user = pwd.getpwnam("lab")
SITE = "http://127.0.0.1:8791/"
runtime = f"/run/user/{user.pw_uid}"
data = pathlib.Path(f"/home/lab/data-{side}-{turn}")
who = ["runuser", "-u", "lab", "--", "env", "HOME=/home/lab", f"XDG_RUNTIME_DIR={runtime}", f"DBUS_SESSION_BUS_ADDRESS=unix:path={runtime}/bus"]


BEGAN = time.monotonic()


def note(what):
    print("STEP", side, turn, round(time.monotonic() - BEGAN, 1), what, flush=True)


def as_lab(*args, limit=15):
    try:
        return subprocess.run([*who, *args], capture_output=True, text=True, timeout=limit, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired as slow:
        note(f"{args[0]} took over {limit} s")
        return subprocess.CompletedProcess(args, 124, (slow.stdout or b"").decode(), (slow.stderr or b"").decode())


def wait(what, test, limit):
    until = time.monotonic() + limit
    while time.monotonic() < until:
        found = test()
        if found:
            return found
        time.sleep(0.1)
    note(f"NOTHING: no {what} in {limit} s; {globals().get('problem')}; " + subprocess.run(f"tail -c 600 /home/lab/{side}-{turn}.log", shell=True, capture_output=True, text=True).stdout.replace("\n", " / "))
    raise SystemExit(1)


class Control:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.settimeout(15)
        self.s.connect(str(path))
        self.rest, self.n = b"", 0
        self("hello", protocol=4)

    def __call__(self, method, **params):
        self.n += 1
        self.s.sendall((json.dumps({"id": self.n, "method": method, "params": params}) + "\n").encode())
        while True:
            while b"\n" in self.rest:
                line, self.rest = self.rest.split(b"\n", 1)
                reply = json.loads(line)
                if reply.get("id") == self.n:
                    if reply.get("error"):
                        raise RuntimeError(reply["error"])
                    return reply.get("result")
            chunk = self.s.recv(1 << 16)
            if not chunk:
                raise RuntimeError("closed")
            self.rest += chunk


def main_process():
    for entry in pathlib.Path("/proc").iterdir():
        if entry.name.isdigit():
            try:
                command = (entry / "cmdline").read_bytes()
                exe = os.readlink(entry / "exe")
            except OSError:
                continue
            if f"/home/lab/{side}/" in exe and exe.endswith("/ardia") and b"--type=" not in command:
                return int(entry.name)
    return None


def state(pid):
    try:
        return pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] not in "ZX"
    except OSError:
        return False


login = subprocess.run(["systemd-run", "--quiet", "--collect", f"--unit=lab-login-{side}-{turn}-{how}", "-p", "User=lab", "-p", "PAMName=login", "-p", "WorkingDirectory=/home/lab",
                "env", "-u", "XDG_CONFIG_HOME", "HOME=/home/lab", "XDG_SESSION_TYPE=wayland", "XDG_CURRENT_DESKTOP=GNOME", "gnome-session", "--session=gnome"], capture_output=True, text=True, env={"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "XDG_SESSION_CLASS": "user"})
note(f"login {login.returncode} {login.stderr.strip()[:200]}")
display = wait("GNOME display", lambda: next((p.name for p in pathlib.Path(runtime).glob("wayland-?") if p.is_socket()), None) if os.path.isdir(runtime) else None, 60)
note(f"display {display}")
wait("running GNOME session", lambda: "true" in as_lab("gdbus", "call", "--session", "--dest", "org.gnome.SessionManager", "--object-path", "/org/gnome/SessionManager", "--method", "org.gnome.SessionManager.IsSessionRunning").stdout, 60)
note("GNOME runs; " + subprocess.run("loginctl list-sessions --no-legend; systemctl is-active lab-login-*", shell=True, capture_output=True, text=True).stdout.replace("\n", " / ")[:300])
if not back:
    as_lab("mkdir", "-m", "700", str(data))
session = {"version": 2, "profiles": {"default": {"id": "default", "name": "Personal", "color": "#007AFF", "icon": None, "createdAt": 1}}, "profileOrder": ["default"], "windows": [{"id": "w1", "profileId": "default", "incognito": False, "sidebarOpen": True, "frame": [40, 40, 1080, 720], "createdAt": 1, "tabIds": [], "activeTabIds": {}}], "windowOrder": ["w1"], "focusedWindowId": "w1", "tabs": [], "groups": [], "splits": [], "closedTabs": [], "closedWindows": [], "closedGroups": [], "cleanedTabs": [], "settings": {"defaultProfileId": "default", "onboardingCompleted": True, "cliControl": True, "restoreSession": True, "warnBeforeQuitting": False}}
for name, value in {"session.json": session, "telemetry.json": {"version": 2, "sharing": False, "installId": "99999999-2222-4333-8444-555555555555", "decidedAt": 1, "askDoneAt": 1, "epoch": "q", "crashCursor": 1}}.items():
    if back:
        break
    (data / name).write_text(json.dumps(value))
    os.chown(data / name, user.pw_uid, user.pw_gid)
app = subprocess.run(["find", f"/home/lab/{side}", "-maxdepth", "3", "-path", "*bin/ardia"], capture_output=True, text=True).stdout.split()[0]
subprocess.Popen([*who, "systemd-run", "--user", "--quiet", "--scope", "--slice=app.slice", f"--unit=app-gnome-ardia-{turn}.scope", "env", f"WAYLAND_DISPLAY={display}", "XDG_SESSION_TYPE=wayland", "XDG_CURRENT_DESKTOP=GNOME",
                  f"ARDIA_DATA_DIR={data}", "ARDIA_TEST_TELEMETRY_ENDPOINT=http://127.0.0.1:9/x", app, "--no-onboarding", "--password-store=basic"],
                 stdout=open(f"/home/lab/{side}-{turn}.log", "ab"), stderr=subprocess.STDOUT, start_new_session=True)


problem = ""


def connect():
    global problem
    os.seteuid(user.pw_uid)
    try:
        return Control(data / "ArdiaControl.sock")
    except (OSError, RuntimeError, ValueError) as error:
        problem = repr(error)[:200]
        return None
    finally:
        os.seteuid(0)


control = wait("Ardia", connect, 45)
note("Ardia answers")
if back:
    time.sleep(8)
    shell = ("gdbus", "call", "--session", "--dest", "org.gnome.Shell", "--object-path")
    note("overview " + as_lab(*shell, "/org/gnome/Shell", "--method", "org.gnome.Shell.Eval", "Main.overview.hide(); Main.messageTray.getSources().forEach(s => s.destroy()); 1").stdout.strip())
    time.sleep(4)
    taken = as_lab(*shell, "/org/gnome/Shell/Screenshot", "--method", "org.gnome.Shell.Screenshot.Screenshot", "false", "false", f"/home/lab/{side}-{turn}.png")
    note(f"screenshot {taken.stdout.strip()} {taken.stderr.strip()[:200]}")
    kept = json.loads((data / "session.json").read_text())
    print("BACK", json.dumps({"side": side, "tabs": [t.get("url") for t in (kept["tabs"].values() if isinstance(kept["tabs"], dict) else kept["tabs"])]}), flush=True)
    raise SystemExit(0)
if shot:
    for page in "bc":
        control("new_tab", url=f"{SITE}{page}.html")
        time.sleep(1)
control("new_tab", url=f"{SITE}a.html")
time.sleep(14)
if slow:
    subprocess.Popen([*who, "systemd-run", "--user", "--quiet", "--scope", "--slice=app.slice", f"--unit=app-slow-{turn}.scope", "env", f"WAYLAND_DISPLAY={display}", "python3", "/home/lab/probe.py", "gnome", "10", f"/home/lab/slow-{side}-{turn}.jsonl"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    time.sleep(3)
pid = main_process()
fds = as_lab("sh", "-c", f"tr '\\0' '\\n' < /proc/{pid}/cmdline | grep ozone").stdout.strip()
control("new_tab", url=f"{SITE}e.html")
time.sleep(0.2)
ignored = re.search(r"SigIgn:\s*(\w+)", pathlib.Path(f"/proc/{pid}/status").read_text())
place = pathlib.Path(f"/proc/{pid}/cgroup").read_text().strip().split("/")[-1]
early = f"{SITE}e.html" in (data / "session.json").read_text()
asked = time.monotonic()
if slow:
    note(f"asked at {asked:.3f}")
quitting = subprocess.Popen([*who, "gnome-session-quit", "--logout", "--no-prompt"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
order = {}
saved_after = None
while time.monotonic() - asked < 40:
    if saved_after is None and f"{SITE}e.html" in (data / "session.json").read_text():
        saved_after = round(time.monotonic() - asked, 2)
    if "ardia" not in order and not state(pid):
        order["ardia"] = round(time.monotonic() - asked, 2)
    if "display" not in order and not os.path.exists(f"{runtime}/{display}"):
        order["display"] = round(time.monotonic() - asked, 2)
    if len(order) == 2:
        break
    time.sleep(0.01)
time.sleep(1)
print("RESULT", json.dumps({"side": side, "try": turn, "on": fds, "saved_before": early, "tab_saved": f"{SITE}e.html" in (data / "session.json").read_text(), "session_open": json.loads((data / "telemetry.json").read_text()).get("sessionOpen"), "saved_after_s": saved_after, "slow_program": slow, "gone_after_s": order, "quit": quitting.poll(), "place": place, "sigpipe_ignored": bool(int(ignored.group(1), 16) & (1 << 12)), "page_crash_files": subprocess.run(["grep", "-rlE", "page_process_gone|pages_crashed", str(data)], capture_output=True, text=True).stdout.split()[:4]}), flush=True)
