import http.server, json, os, pathlib, re, shutil, signal, socket, sqlite3, subprocess, sys, tempfile, threading, time

side, app, out, scenario = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]), pathlib.Path(sys.argv[4])
WIDTH, HEIGHT = 1100, 760
IMPORT_TITLE = "Import from Another Browser"
SETTINGS = (312, 100, 690, 610)
OTHER_PAGE = "https://example.com/"
OTHER_TITLE = "Pinned on the other computer"
SECOND_PAGE = "https://example.org/"
SECOND_TITLE = "Second pin from there"
SETTINGS_WINDOW = (99, 37, 903, 686)
PAGES = {"/holiday-plans": "Holiday plans", "/shopping-list": "Old shopping list", "/team-calendar": "Team calendar"}


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        title = PAGES.get(self.path)
        self.send_response(200 if title else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(f"<!doctype html><title>{title}</title><body style='font:32px sans-serif;margin:80px'><h1>{title}</h1>".encode())

    def log_message(self, *_):
        pass


pages_server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
threading.Thread(target=pages_server.serve_forever, daemon=True).start()
SHARED = [(f"http://127.0.0.1:{pages_server.server_port}{at}", title) for at, title in list(PAGES.items())[:2]]
CALENDAR = f"http://127.0.0.1:{pages_server.server_port}/team-calendar"
repo = pathlib.Path.cwd()
out.mkdir(parents=True, exist_ok=True)
prepare, steps = [], []
for line in scenario.read_text().splitlines():
    if not line.strip():
        continue
    first, _, rest = line.strip().partition(" ")
    if first == "prepare":
        prepare.append(rest.split(" ", 1))
    else:
        verb, _, value = rest.partition(" ")
        steps.append((float(first), verb, value))

data = pathlib.Path(tempfile.mkdtemp(prefix="ff-", dir=pathlib.Path.home()))
home = data / "home"
config = home / ".config"
config.mkdir(parents=True)
arc = pathlib.Path(os.environ["ARC_FIXTURE"])


def in_home(name):
    return config / "arc" / name.removeprefix("User Data").lstrip("/") if name.startswith("User Data") else config / name


setup = ["setup"] in prepare
if ["arc-app"] in prepare:
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise SystemExit("prepare arc-app only runs on a GitHub runner")
    subprocess.run(["sudo", "mkdir", "-p", "/Applications/Arc.app"], check=True)
for entry in [] if ["no-arc"] in prepare else arc.iterdir():
    target = in_home(entry.name)
    shutil.copytree(entry, target) if entry.is_dir() else shutil.copy(entry, target)
if ["two-profiles"] in prepare:
    subprocess.run([sys.executable, str(pathlib.Path(__file__).with_name("two_profiles.py")), str(config)], check=True)
for action, name in (wanted for wanted in prepare if len(wanted) == 2):
    path = in_home(name)
    if action == "cut":
        whole = path.read_bytes()
        path.write_bytes(whole[: len(whole) // 2])
    elif action == "drop":
        shutil.rmtree(path) if path.is_dir() else path.unlink()
    else:
        raise SystemExit(f"no preparation called {action}")

seed = json.loads(subprocess.run(["node", "--input-type=module", "-e",
    f"import {{buildSessionSeed}} from {json.dumps(str(repo / 'scripts/agent/film-flow-lib.mjs'))};"
    "console.log(JSON.stringify(buildSessionSeed({scenario:{route:'ardia://newtab',seed:{settings:{tabLayout:'sidebar'}}},mode:'light'})))"],
    check=True, capture_output=True, text=True).stdout)
seed["windows"][0]["frame"] = [0, 0, WIDTH, HEIGHT]
own = json.loads(json.dumps(seed))
if ["open-tabs"] in prepare:
    for number, (page, title) in enumerate(SHARED, 1):
        tab = seed["tabs"][0] | {"id": f"tab-shared-{number}", "url": page, "title": title} | {key: int(time.time() * 1000) for key in seed["tabs"][0] if key.endswith("At") and isinstance(seed["tabs"][0][key], int)}
        own["tabs"].append(tab)
        own["windows"][0]["tabIds"].append(tab["id"])
if ["shared-pin"] in prepare:
    pinned = seed["tabs"][0] | {"id": "tab-calendar", "url": CALENDAR, "pinnedUrl": CALENDAR, "title": "Team calendar", "pinned": True, "pinnedAsRow": True}
    own["tabs"].append(pinned)
    own["windows"][0]["tabIds"].append(pinned["id"])
(data / "session.json").write_text(json.dumps(own))
(data / "onboarding.json").write_text('{"version":1,"step":"source"}' if setup else '{"version":1,"completedAt":1}')
(data / "telemetry.json").write_text('{"sharing":false,"installId":null,"decidedAt":1,"askDoneAt":1}')
read, write = os.pipe()
children = [subprocess.Popen(["Xvfb", "-displayfd", str(write), "-screen", "0", f"{WIDTH}x{HEIGHT}x24", "-nolisten", "tcp"], pass_fds=[write], stderr=subprocess.DEVNULL)]
display = ":" + os.read(read, 16).decode().strip()
env = {k: v for k, v in os.environ.items() if not k.startswith("WAYLAND")} | {
    "DISPLAY": display, "HOME": str(home), "ARDIA_DATA_DIR": str(data), "XDG_SESSION_TYPE": "x11", "XDG_CONFIG_HOME": str(config),
    "XDG_DATA_HOME": str(home / ".local/share"), "XDG_CACHE_HOME": str(home / ".cache"), "XDG_STATE_HOME": str(home / ".local/state")}
pointer = [WIDTH // 2, HEIGHT // 2]
scrolled = [0]
shown = [data]


def x(*args, check=True):
    return subprocess.run(["xdotool", *map(str, args)], env=env, check=check, capture_output=True, text=True).stdout.split()


def grab(path, area=(0, 0, WIDTH, HEIGHT)):
    left, top, width, height = area
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "x11grab", "-draw_mouse", "1", "-video_size", f"{width}x{height}", "-i", f"{display}+{left},{top}", "-frames:v", "1", str(path)], check=True)


def import_window():
    for window in x("search", "--onlyvisible", "--name", IMPORT_TITLE, check=False):
        told = subprocess.run(["xwininfo", "-id", window], env=env, check=True, capture_output=True, text=True).stdout
        left, top, width, height = (int(re.search(rf"{name}: +(-?\d+)", told)[1]) for name in ("Absolute upper-left X", "Absolute upper-left Y", "Width", "Height"))
        return left, top, min(width, WIDTH - left), min(height, HEIGHT - top)
    return None


def words(area):
    found = []
    with tempfile.TemporaryDirectory() as folder:
        for look in ("format=gray,scale=iw*3:ih*3:flags=lanczos", "format=gray,negate,scale=iw*3:ih*3:flags=lanczos"):
            grab(f"{folder}/w.png", area)
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f"{folder}/w.png", "-vf", look, f"{folder}/o.png"], check=True)
            text = subprocess.run(["tesseract", f"{folder}/o.png", "-", "--psm", "11", "tsv"], capture_output=True, text=True, check=True, env=os.environ | {"OMP_THREAD_LIMIT": "1"}).stdout
            for row in text.splitlines()[1:]:
                cell = row.split("\t")
                if len(cell) > 11 and cell[11].strip():
                    px, py, pw, ph = (int(v) / 3 for v in cell[6:10])
                    found.append((cell[11].strip(".,:!… "), area[0] + px, area[1] + py, pw, ph))
    return found


def locate(phrase, area, lowest=False, edge=False):
    wanted, seen, places = phrase.split(), words(area), []
    for at in range(len(seen)):
        run = seen[at : at + len(wanted)]
        if [word[0] for word in run] == wanted and max(w[2] for w in run) - min(w[2] for w in run) < 8:
            right = run[-1][1] + run[-1][3]
            places.append((round(right) if edge else round((run[0][1] + right) / 2), round(run[0][2] + run[0][4] / 2)))
    if places:
        return max(places, key=lambda at: at[1]) if lowest else places[0]
    raise LookupError(f"{phrase!r} isn't on screen; it reads: {' '.join(word[0] for word in seen)[:900]}")


def click(at):
    start = tuple(pointer)
    for n in range(1, 21):
        t = 1 - (1 - n / 20) ** 3
        x("mousemove", round(start[0] + (at[0] - start[0]) * t), round(start[1] + (at[1] - start[1]) * t))
        time.sleep(0.015)
    pointer[:] = at
    time.sleep(0.15)
    x("click", 1)


def right_click(at):
    x("mousemove", *at)
    pointer[:] = at
    time.sleep(0.3)
    x("click", 3)


def ask(method, at=None, **params):
    with socket.socket(socket.AF_UNIX) as line:
        line.settimeout(10)
        line.connect(str((at or shown[0]) / "ArdiaControl.sock"))
        line.sendall(json.dumps({"id": 1, "method": method, "params": params}).encode() + b"\n")
        reader = line.makefile()
        while True:
            answer = json.loads(reader.readline())
            if answer.get("id") == 1:
                return answer.get("result", answer)


def until(what, test, seconds):
    end = time.monotonic() + seconds
    while not test():
        if time.monotonic() > end:
            raise RuntimeError(f"{what} didn't happen in {seconds} s")
        time.sleep(0.15)


def launch(at=None, env=env):
    at = at or data
    (at / "ArdiaControl.sock").unlink(missing_ok=True)
    started = subprocess.Popen([str(launcher), *([] if setup else ["--no-onboarding"]), "--ozone-platform=x11", "--password-store=basic"], env=env, stdout=log, stderr=log, start_new_session=True)
    until("the control socket", (at / "ArdiaControl.sock").exists, 90)
    until("the first window", lambda: isinstance(ask("status", at), dict) and ask("status", at).get("started"), 60)
    return started


def kill(started):
    try:
        os.killpg(started.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    subprocess.run(["pkill", "-KILL", "-f", f"{app}/"])
    started.wait(15)
    time.sleep(2)


def dark_button(picture, area=SETTINGS):
    left, top, width, height = area
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(picture), "-vf", f"crop={width}:{height}:{left}:{top},format=gray", "-f", "rawvideo", "-"], check=True, capture_output=True).stdout
    tall, last = 0, None
    for y in range(height):
        row = "".join("#" if value < 48 else "." for value in raw[y * width : (y + 1) * width])
        at = row.find("#" * 45)
        tall = tall + 1 if at >= 0 and (last is None or abs(at - last) < 12) else 0
        last = at if at >= 0 else None
        if tall == 4:
            wide = len(row) - at - len(row[at:].lstrip("#"))
            return left + at + wide // 2, top + y + 9
    raise LookupError("no dark button is on screen")


def reveal(phrase):
    x("mousemove", WIDTH * 2 // 3, HEIGHT // 2)
    pointer[:] = (WIDTH * 2 // 3, HEIGHT // 2)
    missed = "only too low on the page"
    for look in range(16):
        picture = out / f"{side}-looking-for-{phrase.replace(' ', '-').lower()}-{look:02}.png"
        grab(picture)
        try:
            at = dark_button(picture) if phrase == "Turn On" else locate(phrase, SETTINGS)
            if at[1] < 540:
                picture.unlink()
                return at
        except LookupError as problem:
            missed = problem
        x("click", "--repeat", 2, 5)
        time.sleep(0.5)
    raise LookupError(f"{phrase!r} never came up: {missed}")


def scroll_down_to(heading):
    for turns in range(1, 9):
        x("click", "--repeat", 2, 5)
        time.sleep(0.5)
        try:
            at = locate(heading, SETTINGS)
            if at[1] < 640:
                scrolled[0] = turns
                return at
        except LookupError:
            pass
    raise LookupError(f"{heading!r} never came up")


def sync_files():
    shared = data / "Ardia Sync"
    return {"count": (data / "launch-sync.json").read_text() if (data / "launch-sync.json").exists() else None, "shared": sorted(str(p.relative_to(shared)) for p in shared.rglob("*") if p.is_file())}


def turn_sync_on():
    started = launch()
    time.sleep(6)
    x("key", "ctrl+comma")
    time.sleep(3)
    click(reveal("Turn On"))
    until("the shared folder", lambda: sync_files()["shared"], 30)
    time.sleep(8)
    grab(out / f"{side}-prepared-sync-on.png")
    if not list(data.glob("sync-key-*")):
        raise RuntimeError("sync wasn't turned on: there is no key")
    if ["open-tabs"] in prepare:
        before = sync_files()["shared"]
        result["All Open Tabs"] = ask("profiles.update", profile="default", syncTabs=True)
        until("a round with All Open Tabs", lambda: ask("sync.status").get("status") == "updated" and sync_files()["shared"] != before, 60)
        time.sleep(10)
        result["here after turning it on"] = ask("list_tabs")
    ask("quit")
    started.wait(30)
    kill(started)


def pin_on_the_other_computer(number=1):
    page, title = [(OTHER_PAGE, OTHER_TITLE), (SECOND_PAGE, SECOND_TITLE)][number - 1]
    other = data / f"other-computer-{number}"
    other.mkdir()
    key = next(data.glob("sync-key-*"))
    device = key.name.removeprefix("sync-key-")[::-1]
    device = device[number - 1:] + device[:number - 1]
    shutil.copy(key, other / f"sync-key-{device}")
    (other / "sync.json").write_text(json.dumps({"v": 1, "enabled": True, "joining": True, "folder": str(data / "Ardia Sync"), "deviceId": device}))
    session = json.loads(json.dumps(seed))
    pinned = session["tabs"][0] | {"id": f"tab-other-{number}", "url": page, "pinnedUrl": page, "title": title, "customTitle": title, "pinned": True, "pinnedAsRow": True}
    session["tabs"].append(pinned)
    session["windows"][0]["tabIds"].append(pinned["id"])
    (other / "session.json").write_text(json.dumps(session))
    for name in ("onboarding.json", "telemetry.json"):
        shutil.copy(data / name, other / name)
    seen, wrote = os.pipe()
    screen = subprocess.Popen(["Xvfb", "-displayfd", str(wrote), "-screen", "0", f"{WIDTH}x{HEIGHT}x24", "-nolisten", "tcp"], pass_fds=[wrote], stderr=subprocess.DEVNULL)
    children.append(screen)
    before = sync_files()["shared"]
    started = launch(other, env | {"DISPLAY": ":" + os.read(seen, 16).decode().strip(), "ARDIA_DATA_DIR": str(other)})
    until("the other computer's round", lambda: ask("sync.status", other).get("status") == "updated" and sync_files()["shared"] != before, 60)
    time.sleep(10)
    result[f"other computer {number}"] = {"sync": ask("sync.status", other), "tabs": ask("list_tabs", other)}
    ask("quit", other)
    started.wait(30)
    kill(started)


def other_computer_joins():
    other = data / "other-computer"
    other.mkdir()
    key = next(data.glob("sync-key-*"))
    device = key.name.removeprefix("sync-key-")[::-1]
    shutil.copy(key, other / f"sync-key-{device}")
    (other / "sync.json").write_text(json.dumps({"v": 1, "enabled": True, "joining": True, "folder": str(data / "Ardia Sync"), "deviceId": device}))
    (other / "session.json").write_text(json.dumps(seed))
    for name in ("onboarding.json", "telemetry.json"):
        shutil.copy(data / name, other / name)
    seen, wrote = os.pipe()
    children.append(subprocess.Popen(["Xvfb", "-displayfd", str(wrote), "-screen", "0", f"{WIDTH}x{HEIGHT}x24", "-nolisten", "tcp"], pass_fds=[wrote], stderr=subprocess.DEVNULL))
    started = launch(other, env | {"DISPLAY": ":" + os.read(seen, 16).decode().strip(), "ARDIA_DATA_DIR": str(other)})
    try:
        until("both tabs on the other computer", lambda: all(page in json.dumps(ask("list_tabs", other)) for page, _ in SHARED), 90)
    finally:
        result["the other computer after joining"] = {"sync": ask("sync.status", other), "tabs": ask("list_tabs", other)}
    time.sleep(8)
    ask("quit", other)
    started.wait(30)
    kill(started)


def put_back_an_older_session():
    older = (data / "session.json").read_bytes()
    pin_on_the_other_computer()
    started = launch()
    until("the other computer's pin", lambda: OTHER_PAGE in json.dumps(ask("list_tabs")), 60)
    time.sleep(8)
    ask("quit")
    started.wait(30)
    kill(started)
    newer = (data / "session.json").read_bytes()
    marks = [json.loads(saved).get("syncMark") for saved in (older, newer)]
    result["marks of the older and the newer session"] = marks
    if marks[0] == marks[1]:
        raise RuntimeError("both sessions have the same mark, so sync wouldn't compare again")
    (data / "session.json").write_bytes(older)
    (data / "launch-sync.json").write_text('{"unfinishedLoads":2}')


def open_the_other_computer():
    other = next(data.glob("other-computer*"))
    started = launch(other, env | {"ARDIA_DATA_DIR": str(other)})
    shown[0] = other
    return started


def lose_the_key():
    keys = list(data.glob("sync-key-*"))
    if not keys:
        raise RuntimeError("there is no key to lose")
    for key in keys:
        key.unlink()


def crash_while_sync_starts():
    started = launch()
    time.sleep(3)
    grab(out / f"{side}-crash-{len(result.get('after each crash', [])) + 1}.png")
    kill(started)
    result.setdefault("after each crash", []).append(sync_files())


def act(verb, value):
    if verb == "reveal":
        return f"scrolled until it was at {reveal(value)}"
    if verb == "down-to":
        return f"scrolled down until it was at {scroll_down_to(value)}"
    if verb == "back-up":
        x("mousemove", WIDTH * 2 // 3, HEIGHT // 2)
        pointer[:] = (WIDTH * 2 // 3, HEIGHT // 2)
        x("click", "--repeat", 2 * scrolled[0], "--delay", 60, 4)
        return f"scrolled {scrolled[0]} times back up"
    if verb == "open-import":
        x("key", "ctrl+l")
        time.sleep(0.8)
        x("type", "--delay", "45", "Import Browser Data")
        time.sleep(1)
        grab(out / f"{side}-command-bar.png")
        x("key", "Return")
        try:
            until("the import window", import_window, 5)
            return "keyboard"
        except RuntimeError:
            x("key", "Escape")
            answer = ask("eval_command", command="importBrowserData")
            until("the import window", import_window, 5)
            return f"CONTROL SOCKET: {answer}"
    if verb in ("click", "click-lowest"):
        area = import_window() or (0, 0, WIDTH, HEIGHT)
        at = locate(value, area, verb == "click-lowest")
        click(at)
        return f"mouse at {at}"
    if verb == "right-click":
        at = locate(value, (0, 0, WIDTH, HEIGHT))
        right_click(at)
        return f"right click at {at}"
    if verb == "click-in-settings":
        at = locate(value, SETTINGS)
        click(at)
        return f"mouse at {at}"
    if verb == "click-right-of":
        edge, height = locate(value, SETTINGS, edge=True)
        click((edge + 55, height))
        return f"mouse at {(edge + 55, height)}, right of {value}"
    if verb == "lose-key":
        lose_the_key()
        return "deleted the key file"
    if verb == "picture":
        name, _, needed = value.partition(" ")
        x("mousemove", WIDTH - 12, HEIGHT - 12)
        pointer[:] = (WIDTH - 12, HEIGHT - 12)
        time.sleep(0.4)
        grab(out / f"{name}.png", SETTINGS_WINDOW)
        read = " ".join(word[0] for word in words(SETTINGS))
        result.setdefault("pictures", {})[name] = {"reads": read, "count": sync_files()["count"], "sync": ask("sync.status")}
        if needed not in read:
            raise LookupError(f"{needed!r} isn't in the picture")
        return f"took the picture, and it reads {needed!r}"
    if verb == "click-main":
        try:
            at = locate(value, (0, 0, WIDTH, HEIGHT))
        except LookupError:
            at = locate(value, (WIDTH * 2 // 5, 0, WIDTH * 3 // 5, HEIGHT))
        click(at)
        return f"mouse at {at}"
    if verb == "click-primary":
        area = import_window()
        if not area:
            raise LookupError("the import window isn't open")
        at = (area[0] + area[2] - 60, area[1] + area[3] - 28)
        click(at)
        return f"mouse at {at}, the button in the window's lower right corner"
    if verb == "click-at":
        at = tuple(map(int, value.split(",")))
        click(at)
        return f"mouse at {at}"
    if verb == "key":
        x("key", value)
        return "keyboard"
    if verb == "hold":
        return "nothing"
    raise SystemExit(f"no step called {verb}")


result = {"side": side, "scenario": scenario.stem, "prepared": prepare, "files": sorted(str(p.relative_to(config)) for p in config.rglob("*") if p.is_file()), "steps": []}
browser = None
log = open(out / f"{side}-app.log", "w")
try:
    openbox = config / "openbox"
    openbox.mkdir()
    (openbox / "rc.xml").write_text('<?xml version="1.0"?><openbox_config xmlns="http://openbox.org/3.4/rc"><placement><policy>Smart</policy><center>yes</center></placement></openbox_config>')
    children.append(subprocess.Popen(["openbox"], env=env, stderr=subprocess.DEVNULL))
    launcher = next(app.glob("*/bin/ardia"))
    if ["sync-on"] in prepare:
        turn_sync_on()
    if ["other-joins"] in prepare:
        other_computer_joins()
    if ["older-session"] in prepare:
        put_back_an_older_session()
    if ["crash-twice"] in prepare:
        crash_while_sync_starts()
        crash_while_sync_starts()
    if ["lose-key"] in prepare:
        lose_the_key()
    if ["other-computer"] in prepare:
        pin_on_the_other_computer()

    opened_at = [0.0]

    def open_for_good():
        opened = launch()
        opened_at[0] = time.monotonic()
        time.sleep(6)
        result.setdefault("after each opening", []).append(sync_files())
        result["windows"] = {name: x("getwindowgeometry", "--shell", name) for name in x("search", "--onlyvisible", "--name", ".", check=False)}
        return opened

    parts = []

    def record():
        parts.append(out / f"{side}-part{len(parts)}.mp4")
        return subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "x11grab", "-draw_mouse", "1", "-framerate", "30", "-video_size", f"{WIDTH}x{HEIGHT}", "-i", display,
            "-c:v", "libx264", "-preset", "ultrafast", "-crf", "12", "-pix_fmt", "yuv420p", str(parts[-1])], stdin=subprocess.PIPE)

    if not any(verb == "open" for _, verb, _ in steps):
        browser = open_for_good()
    x("mousemove", *pointer)
    recorder = record()
    began = time.monotonic()
    due = 0.0
    caption = ""
    captions = []
    for number, (seconds, verb, value) in enumerate(steps, 1):
        time.sleep(max(0, began + due - time.monotonic()))
        started = time.monotonic() - began
        if verb == "say":
            captions.append([due, value])
            continue
        if verb == "skip-until":
            recorder.communicate(b"q", timeout=20)
            time.sleep(max(0, opened_at[0] + float(value) - time.monotonic()))
            recorder = record()
            began = time.monotonic() - due
            result["steps"].append({"step": f"skip-until {value}", "did": f"not filmed until {round(time.monotonic() - opened_at[0], 1)} s after the start", "count": sync_files()["count"]})
            continue
        if verb == "wait-settled":
            recorder.communicate(b"q", timeout=20)
            try:
                until("the count going", lambda: sync_files()["count"] is None, float(value))
                did = f"not filmed until the count was gone, {round(time.monotonic() - opened_at[0], 1)} s after the start"
            except RuntimeError as problem:
                did = f"FAILED: {problem}"
            recorder = record()
            began = time.monotonic() - due
            result["steps"].append({"step": f"wait-settled {value}", "did": did, "count": sync_files()["count"]})
            continue
        if verb == "await-try":
            try:
                until("the try", lambda: "triedBy" in (sync_files()["count"] or ""), float(value))
                did = f"it began {round(time.monotonic() - opened_at[0], 1)} s after the start"
            except RuntimeError as problem:
                did = f"FAILED: {problem}"
            due = time.monotonic() - began
            result["steps"].append({"step": f"await-try {value}", "did": did, "count": sync_files()["count"]})
            continue
        if verb == "await-pin":
            limit, _, page = value.partition(" ")
            try:
                until(f"the pin {page}", lambda: page in json.dumps(ask("list_tabs")), float(limit))
                did = f"it was there {round(time.monotonic() - opened_at[0], 1)} s after the start"
            except RuntimeError as problem:
                did = f"FAILED: {problem}"
            due = time.monotonic() - began
            result["steps"].append({"step": f"await-pin {value}", "did": did, "count": sync_files()["count"]})
            continue
        if verb == "cut":
            recorder.communicate(b"q", timeout=20)
            pin_on_the_other_computer(int(value))
            x("mousemove", *pointer)
            recorder = record()
            began = time.monotonic() - due
            result["steps"].append({"step": f"cut {value}", "did": "the other computer's round, not filmed"})
            continue
        try:
            if verb == "crash":
                crash_while_sync_starts()
                did = "opened Ardia and killed it"
            elif verb == "quit":
                ask("quit")
                browser.wait(30)
                kill(browser)
                did = f"quit Ardia, and the count is {sync_files()['count']}"
            elif verb == "kill":
                kill(browser)
                result.setdefault("after each crash", []).append(sync_files())
                did = "killed Ardia"
            elif verb == "tabs":
                result.setdefault("tabs during the film", {})[value] = ask("list_tabs")
                did = "wrote down the tabs"
            elif verb == "open-other":
                browser = open_the_other_computer()
                did = "opened the other computer's Ardia"
            elif verb == "open":
                browser = open_for_good()
                did = "opened Ardia"
            else:
                did = act(verb, value)
        except (LookupError, RuntimeError, subprocess.CalledProcessError) as problem:
            did = f"FAILED: {problem}"
        took = time.monotonic() - began - started
        due += seconds
        time.sleep(max(0, began + due - 0.4 - time.monotonic()))
        grab(out / f"{side}-{number:02}-{re.sub(r'[^a-z0-9]+', '-', f'{verb} {value}'.lower()).strip('-')}.png")
        result["steps"].append({"step": f"{verb} {value}".strip(), "did": did, "at": round(started, 2), "took": round(took, 2), "late": round(max(0, started - (due - seconds)), 2)})
    time.sleep(max(0, began + due - time.monotonic()))
    recorder.communicate(b"q", timeout=20)
    listed = out / f"{side}-parts.txt"
    listed.write_text("".join(f"file '{part}'\n" for part in parts))
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", str(listed), "-c", "copy", str(out / f"{side}.mp4")], check=True)
    for part in [listed, *parts]:
        part.unlink()
    result["captions"] = captions
    result["seconds"] = due
    result["tabs"] = ask("list_tabs")
    result["at the end"] = sync_files()
finally:
    if browser:
        try:
            ask("quit")
            browser.wait(15)
        except (OSError, ValueError, subprocess.TimeoutExpired) as problem:
            result["quit"] = repr(problem)
        try:
            os.killpg(browser.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        subprocess.run(["pkill", "-KILL", "-f", f"{app}/"])
    for child in reversed(children):
        child.terminate()
    time.sleep(3)
    pages = []
    for file in data.rglob("History"):
        if config in file.parents:
            continue
        try:
            pages += [[str(file.relative_to(data)), *row] for row in sqlite3.connect(f"file:{file}?mode=ro", uri=True).execute("select url, title from urls")]
        except sqlite3.Error as problem:
            pages.append([str(file.relative_to(data)), str(problem)])
    result["history"] = pages
    result["bookmarks"] = {str(file.relative_to(data)): sorted(set(re.findall(r"https?://[a-z.]*\.example[^\"\\ ]*", file.read_text(errors="replace")))) for file in data.rglob("*ookmarks*") if file.is_file() and config not in file.parents}
    (out / f"{side}.json").write_text(json.dumps(result, ensure_ascii=False, indent=1))
    print(json.dumps({k: v for k, v in result.items() if k != "files"}, ensure_ascii=False, indent=1))
