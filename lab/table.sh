set -uo pipefail
want=$1; tries=$2; shift 2; lib=$PWD/target/lab-app.so; mkdir -p target/saves
found=$(find "${AGENT_DOWNLOADS:-$RUNNER_TEMP}" "$PWD" -name artifact.tgz -not -path '*/node_modules/*' 2>/dev/null | head -1); echo "artifact $found"
tar -xzf "$found" -C "$RUNNER_TEMP" && xz -dc "$(find "$RUNNER_TEMP" -name app.so.xz | head -1)" > "$lib" || exit 1
sha256sum "$lib"; v=0.2.53-nightly.7; n=Ardia-$v-linux-x64.tar.xz; u=https://github.com/ardia-browser/ardia/releases/download/v$v
(cd "$RUNNER_TEMP" && curl -fsSL --retry 3 -O "$u/$n" && curl -fsSL --retry 3 -O "$u/$n.sha256" && sha256sum -c "$n.sha256") & get=$!
bash scripts/linux/apt-install.sh xvfb openbox xdotool imagemagick libgtk-3-0t64 libnss3 libxss1 libasound2t64 libgbm1 dbus-x11 xz-utils > "$RUNNER_TEMP/apt.log" 2>&1; echo "tools $?"
wait $get || exit 1
for side in mine n7; do mkdir -p "$HOME/$side"; tar -xJf "$RUNNER_TEMP/$n" -C "$HOME/$side"; done
old=$(find "$HOME/mine" -name libardia_app.so | head -1); install -m 755 "$lib" "$old"
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0 || true
mkdir -p "$HOME/page"; for p in a b c d e; do echo "<title>page $p</title><p>page $p</p>" > "$HOME/page/$p.html"; done
python3 -I -m http.server 8791 --bind 127.0.0.1 --directory "$HOME/page" >/dev/null 2>&1 &
screen=77
one() {
  local side=$1 script=$2 mode=$3 count=$4 moments=$5 app dir
  screen=$((screen + 1)); app=$(find "$HOME/$side" -maxdepth 3 -path '*bin/ardia' | head -1); dir=$HOME/lab-$side-$mode; mkdir -p "$dir"
  sed "s/\":77\"/\":$screen\"/g; s#HOME / f\"s-{MODE}#HOME / f\"s-$side-{MODE}#; s#HOME / f\"x-#HOME / f\"x-$side-#; s#\"pkill\", \"-9\", \"-x\", \"ardia\"#\"true\"#" "lab/saves.py" > "$dir/saves.py"
  sed "s/\":77\"/\":$screen\"/g; s#HOME / f\"x-#HOME / f\"x-$side-#; s#\"pkill\", \"-9\", \"-x\", \"ardia\"#\"true\"#" "lab/extra.py" > "$dir/extra.py"

  Xvfb ":$screen" -screen 0 1280x900x24 >/dev/null 2>&1 & sleep 2; DISPLAY=:$screen openbox >/dev/null 2>&1 & sleep 1
  mkdir -p "$PWD/target/saves/$side"
  DISPLAY=:$screen timeout 2400 dbus-run-session -- python3 -I "$dir/$script" "$app" "$mode" "$PWD/target/saves/$side" "$count" "$moments" > "target/saves/$side-$mode.log" 2>&1
  echo "STEP $side $mode $?"
}
rm -f target/saves/*.log
one mine saves.py main "$tries" 0.2,1,10; one n7 saves.py main 3 0.2
one mine saves.py group "$tries" 0.2; one mine saves.py quit 2 0.2
one n7 saves.py logout 2 0.2; one mine saves.py logout "$tries" 0.2,1,10
for log in target/saves/*.log; do echo "== $log"; cat "$log"; done
