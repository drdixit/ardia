import json, pathlib, subprocess, sys

folder, target, title = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
told = json.loads((folder / "after.json").read_text())
font = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"


def text(name, words, at, size, extra=""):
    file = folder / f"{name}.label"
    file.write_text(words)
    return f"drawtext=fontfile={font}:textfile={file}:expansion=none:fontcolor=white:fontsize={size}:{at}{extra}"


captions = told["captions"]
ends = [start for start, _ in captions[1:]] + [told["seconds"]]
notes = [text(f"note{n}", words, "x=(w-text_w)/2:y=h-38", 22, f":enable='between(t,{start},{end - 0.01})'") for n, ((start, words), end) in enumerate(zip(captions, ends))]
graph = ",".join(["[0:v]pad=iw:ih+100:0:48:0x16181d", text("title", title, "x=16:y=12", 24), *notes, "format=yuv420p[v]"])
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(folder / "after.mp4"), "-filter_complex", graph, "-map", "[v]",
    "-t", str(told["seconds"]), "-r", "30", "-c:v", "libx264", "-preset", "medium", "-crf", "18", "-movflags", "+faststart", target], check=True)
for label in folder.glob("*.label"):
    label.unlink()
