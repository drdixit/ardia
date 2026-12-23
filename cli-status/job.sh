#!/usr/bin/env bash
set -uo pipefail
key=${ENGINE:?the full engine key} v=${1:?a published nightly for the package around the builds} pr=${2:?the run that built the app}
out=target/cli-status work=$(mktemp -d "$RUNNER_TEMP/smoke.XXXXXX")
mkdir -p "$out"
finish() { echo "VERDICT | $1 | $SECONDS s"; exit 0; }
get() (
  set -euo pipefail
  mkdir -p "$work/$1" && cd "$work/$1"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 600 -o "$3" "https://github.com/ardia-browser/ardia/releases/download/$2/$3"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 -o "$3.sha256" "https://github.com/ardia-browser/ardia/releases/download/$2/$3.sha256"
  sha256sum -c "$3.sha256"
)
get app "v$v" "Ardia-$v-linux-x64.tar.xz" & a=$!
(set -euo pipefail; mkdir -p "$work/cli" && cd "$work/cli" && f=ardia-cli-0.12.1-linux-x64.tar.gz && curl -fsSL --retry 3 --connect-timeout 10 --max-time 300 -o "$f" "https://github.com/ardia-browser/plugins/releases/download/cli-v0.12.1/$f" && echo "3e4c553e8375f7c3a58fbc5a0f579d82680501776523f52b8318e58386106964  $f" | sha256sum -c && tar -xzf "$f") & c=$!
get engine "engine-${key:0:12}" "ArdiaCore-${key:0:12}-linux-x64.tar.xz" & b=$!
scripts/linux/apt-install.sh xvfb xauth xfwm4 xdotool x11-xserver-utils dbus x11-utils  dbus-x11 gnome-keyring xcompmgr mesa-vulkan-drivers libvulkan1 bubblewrap libxtst6 >"$out/packages.log" 2>&1 || finish "NOT RUN, packages: $(tail -1 "$out/packages.log" | cut -c1-200)"
wait $a || finish "NOT RUN, the download of $v"
wait $b || finish "NOT RUN, the download of the engine"
wait $c || finish "NOT RUN, the download of the command"
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0
core=$work/core/ardiacore-linux-x64
python3 -I scripts/linux/runtime_files.py unpack --archive "$work/engine/"*.tar.xz --into "$work/core" --key "$key" >/dev/null || finish "NOT RUN, unpacking the engine"
assemble() {
  local tree=$work/$1 runtime=$work/$1/ardia/lib/ardia name
  mkdir -p "$tree" "$work/bins-$1" && tar -xJf "$work/app/"*.tar.xz -C "$tree" || return 1
  tar -C "$work/bins-$1" -xf "$AGENT_DOWNLOADS/$2/linux-ci-bins-x64/linux-bins.tar.zst" libardia_app_host.so || return 1
  cp "$runtime/chrome" "$work/shim-$1"
  (set -euo pipefail; python3 -I scripts/linux/runtime_files.py list "${core:?}" | while read -r name; do rm -rf "${runtime:?}/${name:?}"; done) || return 1
  python3 -I scripts/linux/runtime_files.py copy "$core" "$runtime" && mv -f "$runtime/chrome" "$runtime/ardia" || return 1
  if [ -f "$runtime/chrome_sandbox" ]; then mv -f "$runtime/chrome_sandbox" "$runtime/chrome-sandbox"; fi
  cp "$work/shim-$1" "$runtime/chrome" && chmod 755 "$runtime/chrome" && cp --remove-destination "$work/bins-$1/libardia_app_host.so" "$runtime/libardia_app.so" || return 1
  echo "$1 is ready at $SECONDS s: $(sha256sum <"$runtime/libardia_app.so" | cut -c1-16)"
}
assemble built "$pr" || finish "NOT RUN, putting the app together"
app=$(find "$work/built" -path '*/bin/ardia' | head -1) cli=$(find "$work/cli" -type f -name ardia -perm -u+x | head -1)
[ -n "$app" ] && [ -n "$cli" ] || finish "NOT RUN, no program found"
export DISPLAY=:113 XDG_SESSION_TYPE=x11 LANG=C.UTF-8 ARDIA_TELEMETRY=0
unset ARDIA_DATA_DIR ARDIA_CONFIG_HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME WAYLAND_DISPLAY
setsid Xvfb :113 -screen 0 1400x900x24 -nolisten tcp +extension GLX +extension Composite >/dev/null 2>&1 </dev/null &
sleep 2; HOME=$work setsid dbus-run-session -- xfwm4 --compositor=off >/dev/null 2>&1 </dev/null & sleep 4
echo "command: $(HOME=$work "$cli" --version 2>&1 | head -1)" | tee "$out/results.txt"
for try in 1 2 3 4 5 6; do for where in default scratch; do
  h=$(mktemp -d "$HOME/s.XXXXXX"); d=$h/.local/share/ardia-gpui; set --
  if [ $where = scratch ]; then d=$h/data; mkdir -m 700 "$d"; set -- "ARDIA_DATA_DIR=$d"; fi
  env HOME="$h" "$@" "$app" --no-onboarding --ozone-platform=x11 --password-store=basic --no-sandbox >/dev/null 2>&1 </dev/null & p=$!
  for _ in $(seq 100); do [ -S "$d/ArdiaControl.sock" ] && break; sleep 0.3; done; sleep 4
  at=$(date +%s%3N); rc=0; said=$(env HOME="$h" "$@" timeout 25 "$cli" call status --json --timeout 15 2>&1) || rc=$?
  echo "$where $try: socket $([ -S "$d/ArdiaControl.sock" ] && echo there || echo missing), exit $rc, $(($(date +%s%3N) - at)) ms, $(printf %s "$said" | tr '\n' ' ' | cut -c1-300)" | tee -a "$out/results.txt"
  kill $p; for _ in $(seq 30); do kill -0 $p 2>/dev/null || break; sleep 0.2; done; kill -9 $p 2>/dev/null; wait $p 2>/dev/null
done; done
finish done
