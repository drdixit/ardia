import json, os, pathlib, pwd, re, subprocess, sys, time
desktop, way, delay, how = sys.argv[1:5]
user = pwd.getpwnam("lab")
runtime = f"/run/user/{user.pw_uid}"
name = f"{desktop}-{way}-{delay}-{how}"
who = ["runuser", "-u", "lab", "--", "env", "HOME=/home/lab", f"XDG_RUNTIME_DIR={runtime}", f"DBUS_SESSION_BUS_ADDRESS=unix:path={runtime}/bus"]
log = pathlib.Path(f"/home/lab/{name}.jsonl")
log.unlink(missing_ok=True)
SETUP = {"gnome": ("GNOME", ["gnome-session", "--session=gnome"]), "kde": ("KDE", ["startplasma-wayland"])}[desktop]
QUIT = {"gnome-session-quit": ["gnome-session-quit", "--logout", "--no-prompt"],
        "force": ["gnome-session-quit", "--logout", "--force"],
        "shutdown-dialog": ["gdbus", "call", "--session", "--dest", "org.gnome.SessionManager", "--object-path", "/org/gnome/SessionManager", "--method", "org.gnome.SessionManager.Logout", "1"],
        "plasma": ["gdbus", "call", "--session", "--dest", "org.kde.Shutdown", "--object-path", "/Shutdown", "--method", "org.kde.Shutdown.logout"]}[how]


def note(what):
    print("NOTE", name, what, flush=True)


def lab(*args, limit=15):
    try:
        return subprocess.run([*who, *args], capture_output=True, text=True, timeout=limit, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(args, 124, "", "timeout")


def wait(what, test, limit):
    until = time.monotonic() + limit
    while time.monotonic() < until:
        found = test()
        if found:
            return found
        time.sleep(0.1)
    note(f"NOTHING: no {what} in {limit} s")
    raise SystemExit(1)


def display():
    return next((p.name for p in pathlib.Path(runtime).glob("wayland-?") if p.is_socket()), None) if os.path.isdir(runtime) else None


def rows():
    return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []


wait("quiet start", lambda: not display(), 20)
subprocess.run(["systemd-run", "--quiet", "--collect", f"--unit=login-{name}", "-p", "User=lab", "-p", "PAMName=login", "-p", "WorkingDirectory=/home/lab", "-p", f"StandardOutput=append:/home/lab/{desktop}.log", "-p", f"StandardError=append:/home/lab/{desktop}.log",
                "env", "HOME=/home/lab", "XDG_SESSION_TYPE=wayland", f"XDG_CURRENT_DESKTOP={SETUP[0]}", *SETUP[1]], env={"PATH": "/usr/sbin:/usr/bin:/sbin:/bin"})
shown = wait(f"{desktop} display", display, 60)
if desktop == "gnome":
    wait("running session", lambda: "true" in lab("gdbus", "call", "--session", "--dest", "org.gnome.SessionManager", "--object-path", "/org/gnome/SessionManager", "--method", "org.gnome.SessionManager.IsSessionRunning").stdout, 60)
else:
    wait("logout service", lambda: "logout" in lab("gdbus", "introspect", "--session", "--dest", "org.kde.Shutdown", "--object-path", "/Shutdown").stdout, 60)
time.sleep(3)
subprocess.Popen([*who, "systemd-run", "--user", "--quiet", "--scope", "--slice=app.slice", f"--unit=app-probe-{os.getpid()}.scope", "env", f"WAYLAND_DISPLAY={shown}", f"XDG_CURRENT_DESKTOP={SETUP[0]}", "python3", "/home/lab/probe.py", way, delay, str(log)],
                 stdout=open(f"/home/lab/{name}.err", "ab"), stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
wait("probe", lambda: any(r["what"] in ("ready", "not offered") for r in rows()), 30)
time.sleep(1.5)
asked = time.monotonic()
quitting = subprocess.Popen([*who, *QUIT], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
until = time.monotonic() + 35
while time.monotonic() < until and not any(r["what"] in ("display gone", "SIGTERM") for r in rows()):
    time.sleep(0.05)
time.sleep(1.5)
print("RESULT", json.dumps({"case": name, "events": [{**r, "t": round(r["t"] - asked, 2)} for r in rows()]}), flush=True)
