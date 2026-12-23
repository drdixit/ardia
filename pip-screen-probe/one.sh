set -euo pipefail
out="$HOME/a14815-app"; mkdir -p "$out" a14815-out
scripts/build-gpui-macos.sh --dev-fast --out "$out" > "$out/build.log" 2>&1 || { tail -60 "$out/build.log"; exit 1; }
echo "built $1 after ${SECONDS}s"
app=$(ls -d "$out"/*.app | head -1)
tar -C "$out" -cf - "$(basename "$app")" | zstd -q -T0 -3 -o "a14815-out/$1.tar.zst"
echo "lastScreenFit mentions: $(grep -c lastScreenFit crates/ardia-engine/src/macos/pip/ArdiaPiPController.mm || true)"
for try in 1 2 3; do
  bash pip-screen-probe/run.sh "$1=$app" 2>&1 | tee "$out/try$try.log"
  grep -q "^PiP open" "$out/try$try.log" && break
  echo "try $try: PiP didn't open"
done
