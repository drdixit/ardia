#!/usr/bin/env bash
set -uo pipefail
run=${1:-} key=${2:-} built=${3:-} root=$PWD; out=$root/target/history; mkdir -p "$out" "$HOME/history"; w=$(mktemp -d "$HOME/history/XXXXXX"); bad=0
say() { echo "$*" | tee -a "$out/results.txt"; }
stop() { say "VERDICT $1 (the job stays green so that the results come back)"; exit 0; }
sudo apt-get update -q > /dev/null 2>&1; sudo apt-get install -y -q xvfb dbus-x11 mold > "$out/apt.log" 2>&1 || stop "FAILED: apt"
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 > /dev/null 2>&1 || true
if [ -n "$run" ]; then
  from=$AGENT_DOWNLOADS/$run/engine-dev-linux-x64; has=$(tr -d '\r\n' < "$from/engine-key" 2>/dev/null)
  [ -n "$key" ] && [ "$has" = "$key" ] || stop "FAILED: the engine's key is '$has', not '$key'"
  archive=$(find "$from" -maxdepth 1 -name 'ArdiaCore-*.tar.xz' ! -name '*-symbols.*' ! -name '*-source.*')
  (cd "$from" && sha256sum -c "$(basename "$archive").sha256") || stop "FAILED: checksum"
  mkdir "$w/after-engine" && tar -xf "$archive" -C "$w/after-engine" || stop "FAILED: unpack"
fi
scripts/linux/fetch-engine.sh --nearest --deepen > "$w/pinned" 2> "$out/fetch.log" || { tail -20 "$out/fetch.log"; stop "FAILED: the pinned engine"; }
pinned=$(tail -1 "$w/pinned"); [ -f "$pinned/manifest.json" ] || stop "FAILED: no engine at '$pinned'"
source=$(git rev-parse HEAD:crates HEAD:third_party HEAD:Cargo.lock | sha256sum | cut -c1-20)
if [ -n "$built" ]; then
  tar -xzf "$AGENT_DOWNLOADS/$built/artifact.tgz" -C "$w" ./app.so ./app-source && [ "$(cat "$w/app-source")" = "$source" ] || stop "FAILED: the saved app is from other source"
  lib=$w/app.so
else
  lib=$(scripts/linux/build-gpui.sh app-lib --cpu x64 --native 2> "$out/build.log" | tail -1); [ -f "$lib" ] || { tail -40 "$out/build.log"; stop "FAILED: build"; }
fi
cp "$lib" "$out/app.so"; echo "$source" > "$out/app-source"
say "commit $(git rev-parse HEAD), app $(sha256sum "$lib" | cut -c1-16), after ${run:-none} ${key:-}, built in $((SECONDS / 60)) min"
side() {
  name=$1 engine=$2; [ -d "$engine" ] || { say "WRONG  no $name engine at '$engine'"; bad=1; return; }
  say "=== $name, engine $(python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m.get("source_commit"), m.get("chromium_version"))' "$engine/manifest.json" 2>&1)"
  python3 scripts/linux/package.py --out "$engine" --app-lib "$lib" --stage-only "$w/$name" --no-ubo-seed --allow-host-glibc > "$out/package-$name.log" 2>&1 || { tail -20 "$out/package-$name.log"; say "WRONG  $name wasn't packaged"; bad=1; return; }
  timeout 900 xvfb-run -a -s "-screen 0 1440x960x24" dbus-run-session -- node ci-history/check.mjs "$w/$name" "$name" > "$out/$name.txt" 2>&1 || bad=1
  tee -a "$out/results.txt" < "$out/$name.txt"
}
side before "$pinned"
[ -z "$run" ] || side after "$w/after-engine/ardiacore-linux-x64"
[ $bad = 0 ] && stop "passed" || stop "SOMETHING IS WRONG"
