set -uo pipefail
out=$PWD/target/saves; mkdir -p "$out"; new=0.2.53-nightly.9 old=0.2.52
fetch() { local n=Ardia-$1-linux-x64.tar.xz; (cd "$RUNNER_TEMP" && curl -fsSL --retry 3 -O "https://github.com/ardia-browser/ardia/releases/download/v$1/$n" && curl -fsSL --retry 3 -O "https://github.com/ardia-browser/ardia/releases/download/v$1/$n.sha256" && sha256sum -c "$n.sha256"); }
fetch $new & a=$!
for turn in 1 2 3; do bash scripts/linux/apt-install.sh xvfb xauth libvulkan1 mesa-vulkan-drivers bubblewrap libnss3 libatk-bridge2.0-0t64 libcups2t64 libxkbcommon-x11-0 libwayland-client0 libwayland-cursor0 libwayland-egl1 gnome-keyring libgbm1 libasound2t64 libgtk-3-0t64 libsecret-1-0 xz-utils zstd dbus-x11 x11-utils xcompmgr ffmpeg sway grim wtype wf-recorder > "$out/apt.log" 2>&1 && break; echo "apt turn $turn failed"; tail -3 "$out/apt.log"; done
wait $a || exit 1
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0 || true
export HOME="$RUNNER_TEMP/wayland-home" XDG_RUNTIME_DIR="$RUNNER_TEMP/wayland-runtime"; unset XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME; mkdir -m 700 "$HOME" "$XDG_RUNTIME_DIR"
one() {
  local v=$1 run=$2 name=$1-$2
  python3 -I lab/watch.py "$out/watch-$name.jsonl" & local w=$!
  timeout -k 30s 4m scripts/linux/keyring-session node scripts/linux/smoke-gpui.mjs --package "$RUNNER_TEMP/Ardia-$v-linux-x64.tar.xz" --expected-version "$v" --require-ubo --wayland --record --logout --out "$RUNNER_TEMP/smoke-$name" > "$out/smoke-$name.log" 2>&1; local rc=$?
  sleep 0.5; kill $w; wait $w 2>/dev/null
  echo "RUN $name exit $rc $(grep -E '^FAIL|^PASS  logout' "$out/smoke-$name.log" | head -3 | tr '\n' ' ')"
  grep -v '"passes"' "$out/watch-$name.jsonl" | cut -c1-700 | sed "s/^/SEEN $name /"
}
python3 lab/old-rule.py || exit 1
run=0; while [ $SECONDS -lt 1500 ] && [ $run -lt "${1:-40}" ]; do run=$((run+1)); one $new $run; grep -E "^INFO  logout|^OLDRULE SECOND" "$out/smoke-$new-$run.log"; done
exit 0
