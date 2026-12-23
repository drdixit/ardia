#!/usr/bin/env bash
set -uo pipefail
run=${1:-} key=${2:-} built=${3:-} w=target/history-work out=$PWD/target/history-win; mkdir -p "$out" "$w"; bad=0; : > "$out/results.txt"
say() { echo "$*" | tee -a "$out/results.txt"; }
stop() { say "VERDICT $1 (the job stays green so that the results come back)"; exit 0; }
step() {
  name=$1 limit=$2; shift 2; status=0; begun=$SECONDS
  node ci-history/win-step.mjs "$limit" "$out/$name.log" "$@" || status=$?
  say "step $name: $status after $((SECONDS - begun)) s"; [ $status = 0 ] || tail -n 30 "$out/$name.log"; return $status
}
tar=$(cygpath -w "$(cygpath -u "$SYSTEMROOT")/System32/tar.exe")
if [ -n "$run" ]; then
  from=$(cygpath -u "$AGENT_DOWNLOADS")/$run/engine-dev-win-x64; has=$(tr -d '\r\n' < "$from/engine-key" 2>/dev/null)
  [ -n "$key" ] && [ "$has" = "$key" ] || stop "FAILED: the engine's key is '$has', not '$key'"
  (cd "$from" && sha256sum -c SHA256SUMS) || stop "FAILED: checksum"
  mkdir -p "$w/after-engine"; step unpack 900 "$tar" -xf "$(cygpath -w "$from/ardia-chromium-win-x64.zip")" -C "$(cygpath -w "$PWD/$w/after-engine")" || stop "FAILED: unpack"
fi
read -r release asset sum <<< "$(node -p 'const p=require("./scripts/windows/engine/prebuilt.json"); [p.release, p.x64.asset, p.x64.sha256].join(" ")')"
mkdir -p "$w/before-engine"; step download-pinned 900 curl -fsSL --retry 3 -o "$w/pinned.zip" "https://github.com/ardia-browser/ardia/releases/download/$release/$asset" || stop "FAILED: the pinned engine"
[ "$(sha256sum "$w/pinned.zip" | cut -d' ' -f1)" = "$sum" ] || stop "FAILED: the pinned engine's checksum"
step unpack-pinned 900 "$tar" -xf "$(cygpath -w "$PWD/$w/pinned.zip")" -C "$(cygpath -w "$PWD/$w/before-engine")" || stop "FAILED: the pinned engine"
pinned=$(dirname "$(find "$w/before-engine" -maxdepth 2 -name chrome.exe | head -1)"); [ -f "$pinned/chrome.exe" ] || stop "FAILED: no chrome.exe in the pinned engine"
source=$(git rev-parse HEAD:crates HEAD:third_party HEAD:Cargo.lock | sha256sum | cut -c1-20) dll=target/ci-package/ardia_app_host.dll
if [ -n "$built" ]; then
  tar -xzf "$(cygpath -u "$AGENT_DOWNLOADS")/$built/artifact.tgz" -C "$w" ./app.dll ./app-source && [ "$(cat "$w/app-source")" = "$source" ] || stop "FAILED: the saved app is from other source"
  dll=$w/app.dll
else step build 4500 cargo build --locked --profile ci-package -p ardia-app-host || stop "FAILED: build"; fi
cp "$dll" "$out/app.dll"; echo "$source" > "$out/app-source"
say "commit $(git rev-parse HEAD), app $(sha256sum "$dll" | cut -c1-16), after ${run:-none} ${key:-}, built in $((SECONDS / 60)) min"
side() {
  name=$1 engine=$2; say "=== $name"
  step "assemble-$name" 600 pwsh -NoProfile -File scripts/windows/assemble-gpui.ps1 -Engine "$engine" -AppDll "$dll" -LauncherName Ardia.exe -TestBuild -NoUboSeed -Out "$w/$name" || { bad=1; return; }
  step "$name" 900 node ci-history/check.mjs "$w/$name" "$name" || bad=1
  tee -a "$out/results.txt" < "$out/$name.log"
}
side before "$pinned"
[ -z "$run" ] || side after "$w/after-engine/chrome-win"
[ $bad = 0 ] && stop "passed" || stop "SOMETHING IS WRONG"
