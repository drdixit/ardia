set -uo pipefail
mkdir -p target/saves; out=$PWD/target/saves; rm -f "$out"/*
found=$(find "$AGENT_DOWNLOADS" -name artifact.tgz | head -1); tar -xzf "$found" -C "$RUNNER_TEMP" || exit 1
v=0.2.53-nightly.7; n=Ardia-$v-linux-x64.tar.xz; u=https://github.com/ardia-browser/ardia/releases/download/v$v
(cd "$RUNNER_TEMP" && curl -fsSL --retry 3 -O "$u/$n" && curl -fsSL --retry 3 -O "$u/$n.sha256" && sha256sum -c "$n.sha256") & get=$!
bash scripts/linux/apt-install.sh xvfb openbox xdotool imagemagick ffmpeg libgtk-3-0t64 libnss3 libxss1 libasound2t64 libgbm1 dbus-x11 xz-utils > "$RUNNER_TEMP/apt.log" 2>&1; echo "STEP tools $?"
wait $get || exit 1
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0 || true
mkdir -p "$HOME/page"; i=0
for p in "a:Mail:#dbeafe" "b:Calendar:#dcfce7" "c:Recipes:#fef9c3" "e:Just opened:#fecaca"; do IFS=: read -r f t c <<<"$p"; echo "<title>$t</title><body style='margin:0;background:$c;font:700 72px sans-serif;display:grid;place-items:center;height:100vh'>$t" > "$HOME/page/$f.html"; done
python3 -I -m http.server 8791 --bind 127.0.0.1 --directory "$HOME/page" >/dev/null 2>&1 &
Xvfb :77 -screen 0 1280x900x24 >/dev/null 2>&1 & sleep 2; DISPLAY=:77 openbox >/dev/null 2>&1 & sleep 1
for side in before after; do
  mkdir -p "$HOME/$side"; tar -xJf "$RUNNER_TEMP/$n" -C "$HOME/$side"
  [ "$side" = before ] || xz -dc "$(find "$RUNNER_TEMP" -name app.so.xz | head -1)" > "$(find "$HOME/$side" -name libardia_app.so)"
  app=$(find "$HOME/$side" -maxdepth 3 -path '*bin/ardia' | head -1)
  DISPLAY=:77 timeout 200 dbus-run-session -- python3 -I lab/film.py "$app" film "$out" 1 0.2 "$side"; echo "STEP $side $?"
done
