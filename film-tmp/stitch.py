import json, pathlib, subprocess, sys

folder, target, before, after = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
told = json.loads((folder / "after.json").read_text())
font = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"


def text(name, words, at, size, extra=""):
    file = folder / f"{name}.label"
    file.write_text(words)
    return f"drawtext=fontfile={font}:textfile={file}:expansion=none:fontcolor=white:fontsize={size}:{at}{extra}"


captions = told["captions"]
ends = [start for start, _ in captions[1:]] + [told["seconds"]]
notes = ",".join(text(f"note{n}", words, "x=(w-text_w)/2:y=h-38", 24, f":enable='between(t,{start},{end - 0.01})'") for n, ((start, words), end) in enumerate(zip(captions, ends)))
graph = (f"[0:v]pad=iw+12:ih+48:0:48:0x16181d,{text('before', before, 'x=16:y=12', 24)}[l];"
         f"[1:v]pad=iw:ih+48:0:48:0x16181d,{text('after', after, 'x=16:y=12', 24)}[r];"
         f"[l][r]hstack,pad=iw:ih+52:0:0:0x16181d{',' + notes if notes else ''},format=yuv420p[v]")
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(folder / "before.mp4"), "-i", str(folder / "after.mp4"), "-filter_complex", graph, "-map", "[v]",
    "-t", str(told["seconds"]), "-r", "30", "-c:v", "libx264", "-preset", "medium", "-crf", "18", "-movflags", "+faststart", target], check=True)
for label in folder.glob("*.label"):
    label.unlink()
