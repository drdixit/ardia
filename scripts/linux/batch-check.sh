#!/bin/bash
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
here=$PWD/scripts/linux; out=$PWD/target/batch-check; mkdir -p "$out"; . "$here/checked-engine.sh"
run=${1:?engine run} key=${2:?engine key} commit=${3:?engine commit} bins=${4:?linux run with the app library} version=${5:?nightly for the other files} old=${6:?its engine} oldsum=${7:?its sha256}
stop() { echo "RESULT nothing more ran: $1"; exit 0; }
"$here/apt-install.sh" xvfb xauth fonts-dejavu-core dbus dbus-x11 libglib2.0-bin fuse3 patchelf binutils zstd xz-utils libvulkan1 mesa-vulkan-drivers libnss3 libnspr4 libatk1.0-0t64 libatk-bridge2.0-0t64 libatspi2.0-0t64 libcups2t64 libxcb-xinput0 libxcb-xkb1 libxcursor1 libxi6 libxinerama1 libxtst6 libxkbcommon-x11-0 libwayland-client0 libwayland-cursor0 libwayland-egl1 libgbm1 libasound2t64 libsecret-1-0 > "$out/apt.log" 2>&1 || { tail -5 "$out/apt.log"; stop "package install failed"; }
echo "machine: $(. /etc/os-release; echo "$PRETTY_NAME"), kernel $(uname -r), $(nproc) processors, AppArmor $(cat /sys/module/apparmor/parameters/enabled 2>/dev/null), user namespace setting $(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo missing), /dev/fuse $(stat -c %A /dev/fuse), checkout $(git log -1 --format=%h)"
releases=https://github.com/ardia-browser/ardia/releases/download; work=$(mktemp -d /var/tmp/batch.XXXXXX); mkdir -p "$work"/{app,before-engine,bins}
name=Ardia-$version-linux-x64.tar.xz; archive=ArdiaCore-${old:0:12}-linux-x64.tar.xz
curl -fsSL --retry 3 -o "$work/$name" "$releases/v$version/$name" & curl -fsSL --retry 3 -o "$work/$name.sha256" "$releases/v$version/$name.sha256" & curl -fsSL --retry 3 -o "$work/$archive" "$releases/engine-${old:0:12}/$archive" & wait
[ "$(sha256sum < "$work/$name" | cut -d' ' -f1)" = "$(grep -oE '^[0-9a-f]{64}' "$work/$name.sha256")" ] || stop "$version has a wrong checksum"
[ "$(sha256sum < "$work/$archive" | cut -d' ' -f1)" = "$oldsum" ] || stop "the published engine has a wrong checksum"
tar -xf "$work/$name" -C "$work/app" --strip-components=1 & tar -xf "$work/$archive" -C "$work/before-engine" & tar -I 'zstd -d -T0' -xf "$AGENT_DOWNLOADS/$bins/linux-ci-bins-x64/linux-bins.tar.zst" -C "$work/bins" & wait
checked_engine "$AGENT_DOWNLOADS/$run/engine-dev-linux-x64" "$key" "$work/after-engine" || stop "the new engine isn't the wanted one"
python3 -I - "$work" "$commit" <<'P' || stop "another engine"
import json, sys
for side in ("before", "after"):
    m = json.load(open(f"{sys.argv[1]}/{side}-engine/ardiacore-linux-x64/manifest.json"))
    print(side, "engine:", {k: m.get(k) for k in ("source_commit", "chromium_version", "target_os", "target_cpu")})
    if m.get("target_cpu") != "x64" or (side == "after" and m.get("source_commit") != sys.argv[2]):
        raise SystemExit("another engine")
P
for side in before after; do (
  python3 scripts/linux/package.py --out "$work/$side-engine/ardiacore-linux-x64" --app-lib "$work/bins/libardia_app_host.so" --stage-only "$work/$side" --no-ubo-seed --allow-host-glibc > "$out/stage-$side.log" 2>&1 || exit 1
  cp -an "$work/app/lib/ardia/." "$work/$side/lib/ardia/"
  python3 scripts/linux/package.py --from-stage "$work/$side" --appimage "$work/Ardia-$side.AppImage" --fast > "$out/appimage-$side.log" 2>&1
) & done; wait
[ -x "$work/Ardia-before.AppImage" ] && [ -x "$work/Ardia-after.AppImage" ] || { tail -4 "$out"/stage-*.log "$out"/appimage-*.log; stop "an AppImage wasn't built"; }
cmp "$work/before/lib/ardia/libardia_app.so" "$work/after/lib/ardia/libardia_app.so" && cmp "$here/ardia-launch" "$work/after/lib/ardia/ardia-launch" && echo "both have the same app library, and this checkout's launcher"
diff -rq "$work/before" "$work/after" | sed "s#$work/##g" | sed 's/^/differs: /'
for side in before after; do echo "$side engine contains --ardia-hand-off-only: $(LC_ALL=C grep -aFc -- '--ardia-hand-off-only' "$work/$side/lib/ardia/ardia") lines"; ls -l "$work/Ardia-$side.AppImage" | cut -d' ' -f5-; done
echo "PREPARED after ${SECONDS} s"
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0
if [ -z "${LINKS_ONLY:-}" ]; then
  for turn in before-1 after-1 after-2; do echo "== exit page, $turn"; ONLY_ON=1 bash "$here/exit-page-run.sh" "$work/${turn%-*}/lib/ardia/ardia-launch" "$out/exit-page/$turn" 2> "$out/exit-page-$turn-errors.txt"; done
  echo "== start and quit, after"; timeout 120 node "$here/start-and-quit.mjs" "$work/after" 2> "$out/start-and-quit-errors.txt"
  echo "crash reports of the exit page round: $(find /var/tmp/exit-page-*/data -name '*.dmp' 2>/dev/null | wc -l) from $(ls -d /var/tmp/exit-page-dead-* /var/tmp/exit-page-loop-* 2>/dev/null | wc -l) starts"
fi
for side in after before; do
  mode=$([ $side = after ] && echo new || echo old); echo "== links, $side engine"
  timeout -k 10 600 xvfb-run -a -s "-screen 0 1280x1024x24" dbus-run-session -- node "$here/link-check.mjs" "$work/Ardia-$side.AppImage" "$out/links-$mode" "$mode" 2> "$out/links-$mode-errors.txt"
  tail -3 "$out/links-$mode-errors.txt" | cut -c1-300
done
echo "ALL DONE after ${SECONDS} s"
exit 0
