set -euo pipefail
repo=$PWD
work=$(mktemp -d "$HOME/a14815.XXXX")
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; sleep 1; . "$repo/scripts/lib/launchservices.sh"; ardia_ls_forget "$work" || true; rm -rf "$work"; }
trap cleanup EXIT
sw_vers
measure() {
  local label=$1 source=$2 dir="$work/$1"
  mkdir -p "$dir"; mkdir -m 700 "$dir/d"
  ditto "$source" "$dir/Ardia.app"
  local app="$dir/Ardia.app"
  clang -fobjc-arc -O1 -dynamiclib -framework AppKit -o "$dir/probe.dylib" "$repo/pip-screen-probe/probe.m"
  cat > "$dir/ent.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/><key>com.apple.security.cs.allow-dyld-environment-variables</key><true/><key>com.apple.security.cs.allow-jit</key><true/><key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/></dict></plist>
P
  codesign --force --deep --sign - --options runtime --entitlements "$dir/ent.plist" "$app" 2>&1 | tail -2
  codesign --force --sign - "$dir/probe.dylib"
  echo '{"version":1,"completedAt":1}' > "$dir/d/onboarding.json"
  echo '{"sharing":false,"installId":null,"decidedAt":1,"askDoneAt":1}' > "$dir/d/telemetry.json"
  local exe="$app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c "Print CFBundleExecutable" "$app/Contents/Info.plist")"
  echo "=== $label $(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")"
  ARDIA_BACKGROUND=1 ARDIA_TEST_INPUT=1 ARDIA_DATA_DIR="$dir/d" PROBE_LOG="$dir/log" DYLD_INSERT_LIBRARIES="$dir/probe.dylib" "$exe" --background --data-dir "$dir/d" --disable-features=MediaRouter >"$dir/app.out" 2>&1 &
  local pid=$!; pids+=("$pid")
  node "$repo/pip-screen-probe/open-pip.mjs" "$dir/d/ArdiaControl.sock" > "$dir/open.out" 2>&1 &
  local opener=$!; pids+=("$opener")
  for _ in $(seq 400); do grep -q '^END' "$dir/log" 2>/dev/null && break; kill -0 "$pid" 2>/dev/null || { echo "app exited"; tail -30 "$dir/app.out"; break; }; sleep 1; done
  cat "$dir/open.out" "$dir/log"
  kill "$opener" "$pid" 2>/dev/null || true; sleep 3; kill -9 "$pid" 2>/dev/null || true
}
if [ "${1:-}" = nightly ]; then
  curl -fsSL -o "$work/a.zip" https://github.com/ardia-browser/ardia/releases/download/v0.2.53-nightly.8/Ardia-0.2.53-nightly.8.zip
  ditto -xk "$work/a.zip" "$work/x"; rm "$work/a.zip"
  measure nightly8 "$(ls -d "$work"/x/*.app | head -1)"
else
  for a in "$@"; do measure "${a%%=*}" "${a#*=}"; done
fi
