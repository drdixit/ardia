import json, os, pathlib, signal, subprocess, sys, time
source = pathlib.Path(__file__).with_name("saves.py").read_text().split("\nfor turn in range(1, TRIES + 1):")[0]
exec(compile(source, "saves.py", "exec"))
label = sys.argv[6]
data = HOME / f"film-{label}"
data.mkdir(mode=0o700)
start_state = session()
start_state["windows"][0]["frame"] = [60, 90, 1160, 740]
(data / "session.json").write_text(json.dumps(start_state))
(data / "telemetry.json").write_text(json.dumps({"version": 2, "sharing": False, "installId": "99999999-2222-4333-8444-555555555555", "decidedAt": 1, "askDoneAt": 1, "epoch": "q", "crashCursor": 1}))
log = HOME / f"{data.name}.log"
log.touch()
control, pid = start(data, log)
for page in "abc":
    control("new_tab", url=f"{SITE}{page}.html")
    time.sleep(1)
time.sleep(14)
film = subprocess.Popen(["ffmpeg", "-loglevel", "error", "-y", "-f", "x11grab", "-framerate", "30", "-video_size", "1280x900", "-i", ":77", "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(SHOTS / f"{label}.mp4")], stdin=subprocess.PIPE)
marks = {}
began = time.monotonic()
time.sleep(3)
marks["change"] = round(time.monotonic() - began, 2)
control("new_tab", url=f"{SITE}e.html")
time.sleep(0.2)
marks["logout"] = round(time.monotonic() - began, 2)
os.kill(pid, signal.SIGTERM)
while alive(pid):
    time.sleep(0.01)
marks["gone"] = round(time.monotonic() - began, 2)
time.sleep(2)
control, pid = start(data, log)
marks["back"] = round(time.monotonic() - began, 2)
time.sleep(5)
marks["tabs"] = sorted(tabs(control))
marks["end"] = round(time.monotonic() - began, 2)
film.communicate(b"q")
print("FILM", label, json.dumps(marks), flush=True)
os.killpg(os.getpgid(pid), signal.SIGKILL)
