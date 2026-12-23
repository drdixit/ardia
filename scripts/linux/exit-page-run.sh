#!/bin/bash
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); launcher=${1:?launcher}; out=${2:?out}; mkdir -p "$out"
look=(node); [ "$(node -p "typeof WebSocket")" = function ] || look=(node --experimental-websocket)
was=$(cat /proc/sys/kernel/core_pattern); reader=/usr/local/bin/discard-core
printf '#!/bin/sh\nexec cat > /dev/null\n' | sudo tee "$reader" > /dev/null; sudo chmod 755 "$reader"
pattern() { printf '%s' "$1" | sudo tee /proc/sys/kernel/core_pattern > /dev/null; }
trap 'pattern "$was"; sudo rm -f "$reader"' EXIT
round() {
  local kind
  for kind in ${KINDS:-dead loop}; do
    timeout -k 10 150 xvfb-run -a -s "-screen 0 1280x1024x24" dbus-run-session -- "${look[@]}" "$here/exit-page-check.mjs" "$launcher" "$out" "$kind" "$1" > "$out/$kind-$1.log" 2>&1 &
  done
  wait
}
ulimit -c 0
echo "core dumps on this machine go to: $was; node $(node --version)"
[ -z "${AS_FOUND:-}" ] || round ubuntu
pattern "|$reader"; ARDIA_CORE_DUMPS=full round on
[ -z "${SMALL:-}" ] || round small
[ -n "${ONLY_ON:-}" ] || { pattern core; round off; }
for log in "$out"/*.log; do
  name=$(basename "$log" .log)
  if grep -q RESULT "$out/$name/result.txt" 2>/dev/null; then cat "$out/$name/result.txt"; else echo "RESULT $name did not finish: $(grep -m1 -i error "$log" | cut -c1-200)"; fi
done
exit 0
