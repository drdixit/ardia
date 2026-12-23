set -uo pipefail
mode=$1 tries=$2 lib=${3:-} script=${4:-saves.py}; v=0.2.53-nightly.7; n=Ardia-$v-linux-x64.tar.xz; u=https://github.com/ardia-browser/ardia/releases/download/v$v
(cd "$RUNNER_TEMP" && curl -fsSL --retry 3 -O "$u/$n" && curl -fsSL --retry 3 -O "$u/$n.sha256" && sha256sum -c "$n.sha256") & get=$!
bash scripts/linux/apt-install.sh xvfb openbox xdotool imagemagick libgtk-3-0t64 libnss3 libxss1 libasound2t64 libgbm1 dbus-x11 xz-utils > "$RUNNER_TEMP/apt.log" 2>&1; echo "tools $?"
wait $get || exit 1
mkdir -p "$HOME/n7" target/saves; tar -xJf "$RUNNER_TEMP/$n" -C "$HOME/n7"
app=$(find "$HOME/n7" -maxdepth 3 -path '*bin/ardia' | head -1)
if [ -n "$lib" ]; then old=$(find "$HOME/n7" -name libardia_app.so | head -1); install -m 755 "$lib" "$old"; echo "app library replaced: $(sha256sum "$old" | cut -c1-12)"; fi
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0 || true
Xvfb :77 -screen 0 1280x900x24 >/dev/null 2>&1 & export DISPLAY=:77; sleep 2
openbox >/dev/null 2>&1 &
mkdir -p "$HOME/page"; for p in a b c d e; do echo "<title>page $p</title><p>page $p</p>" > "$HOME/page/$p.html"; done
python3 -I -m http.server 8791 --bind 127.0.0.1 --directory "$HOME/page" >/dev/null 2>&1 &
sleep 1
timeout 2100 dbus-run-session -- python3 -I "lab/$script" "$app" "$mode" "$PWD/target/saves" "$tries"
