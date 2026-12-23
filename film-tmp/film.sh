#!/usr/bin/env bash
set -euo pipefail
root=$PWD
kit=$(cd "$(dirname "$0")" && pwd)
out=$root/target/film
work=$HOME/film
nightly=${NIGHTLY:?the release whose package supplies the engine, such as 0.2.53-nightly.7}
after_sha=${AFTER_SHA:?}
before_sha=${BEFORE_SHA:-}
mkdir -p "$out" "$work/kit"
cp "$kit"/* "$work/kit/"
name=Ardia-$nightly-linux-x64.tar.xz
from=https://github.com/ardia-browser/ardia/releases/download/v$nightly
[ -z "$(git diff --name-only "$after_sha" HEAD -- crates third_party packages Cargo.toml Cargo.lock 2>/dev/null || (git fetch -q --depth 1 https://github.com/ardia-browser/ardia "$after_sha" && git diff --name-only "$after_sha" HEAD -- crates third_party packages Cargo.toml Cargo.lock))" ] || { echo "the checkout's sources aren't $after_sha"; exit 1; }
compile() {
  local built
  built=$(ARDIA_RELEASE_VERSION="$nightly" scripts/linux/build-gpui.sh app-lib --cpu x64 --native --target-dir "$root/target/film-lib" 2>"$work/$1-build.log" | tail -1) || { tail -40 "$work/$1-build.log"; exit 1; }
  cp "$built" "$work/$1.so"
}
build=
[ -n "${DRY:-}" ] || { compile after & build=$!; }
(sudo apt-get update -qq; sudo apt-get install -y -qq --no-install-recommends xvfb openbox ffmpeg xdotool x11-utils tesseract-ocr tesseract-ocr-eng fonts-dejavu-core fonts-noto-color-emoji) >"$work/apt.log" 2>&1 & apt=$!
(curl -fsSL --retry 3 -o "$work/$name" "$from/$name" && curl -fsSL --retry 3 -o "$work/$name.sha256" "$from/$name.sha256") & fetch=$!
wait $apt || { tail -20 "$work/apt.log"; exit 1; }
wait $fetch
[ "$(cut -d' ' -f1 "$work/$name.sha256")" = "$(sha256sum "$work/$name" | cut -d' ' -f1)" ] || { echo "$name doesn't match its checksum"; exit 1; }
fresh=
engines=packages/ardiacore/prebuilt-engines-linux.tsv
[ -n "${DRY:-}" ] || curl -fsSL "https://raw.githubusercontent.com/ardia-browser/ardia/v$nightly/$engines" | cmp -s - "$engines" || fresh=1
mkdir -p "$work/before" "$work/after"
tar -xJf "$work/$name" -C "$work/before"
[ -z "$build" ] || wait $build
if [ -n "$fresh" ]; then
  engine=$(packages/ardiacore/scripts/fetch-engine.sh --arch linux-x86_64 --nearest --deepen | tail -1)
  mv "$work/before" "$work/nightly"; mkdir "$work/before"
  files=$(dirname "$(find "$work/nightly" -path "*lib/ardia/libardia_app.so")")
  python3 scripts/linux/package.py --cpu x64 --out "$engine" --app-lib "$work/after.so" --content-blocker "$files/Resources/Extensions/ublock" --version "$nightly" --update-verify "$files/ardia-update-verify" --destination "$work/fresh.tar.xz" --fast --no-ubo-seed --allow-host-glibc
  tar -xJf "$work/fresh.tar.xz" -C "$work/before"
  echo "engine: $(basename "$engine"), packaged here because v$nightly has an older one" | tee "$out/builds.txt"
fi
cp -a "$work/before/." "$work/after/"
install() {
  cp "$work/$1.so" "$(find "$work/$1" -path '*lib/ardia/libardia_app.so')"
  echo "$1: app library built from $2, $(sha256sum "$work/$1.so" | cut -c1-16)"
}
if [ -n "${DRY:-}" ]; then echo "DRY RUN: both sides are the published v$nightly package" | tee "$out/builds.txt"; before_sha=; else install after "$after_sha" | tee -a "$out/builds.txt"; fi
cp -R "packages/import/fixtures/home/Library/Application Support/Arc" "$work/arc"
if [ -n "$before_sha" ]; then
  git fetch -q --depth 1 https://github.com/ardia-browser/ardia "$before_sha"
  head=$(git rev-parse HEAD)
  git checkout -q -f --detach "$before_sha"
  compile before
  install before "$before_sha" | tee -a "$out/builds.txt"
  git checkout -q -f --detach "$head"
else
  before_sha=$(git ls-remote https://github.com/ardia-browser/ardia "refs/tags/v$nightly" | cut -f1)
  echo "before: the published v$nightly package, built from $before_sha" | tee -a "$out/builds.txt"
fi
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0 || true
rc=0
film() {
  mkdir -p "$out/$2"
  ARC_FIXTURE="$work/arc" timeout 900 python3 "$work/kit/film.py" "$1" "$work/$3" "$out/$2" "$work/kit/$2.txt" >"$work/$2-$1.log" 2>&1
}
if [ -n "${ONLY_AFTER:-}" ]; then
  cp -a "$work/after" "$work/second"
  first=$1; shift
  film after "$first" after & lane=$!
  for scenario in "$@"; do film after "$scenario" second || rc=1; done
  wait "$lane" || rc=1
  set -- "$first" "$@"
  for scenario in "$@"; do cat "$work/$scenario-after.log"; done
  python3 "$work/kit/single.py" "$out/$first" "$out/$first.mp4" "${AFTER_LABEL:-this change} at ${after_sha:0:10}" || rc=1
  set --
fi
for scenario in "$@"; do
  pids=()
  for side in before after; do
    mkdir -p "$out/$scenario"
    ARC_FIXTURE="$work/arc" timeout 900 python3 "$work/kit/film.py" "$side" "$work/$side" "$out/$scenario" "$work/kit/$scenario.txt" >"$work/$scenario-$side.log" 2>&1 & pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid" || rc=1; done
  cat "$work/$scenario"-*.log
  [ -f "$out/$scenario/before.mp4" ] && [ -f "$out/$scenario/after.mp4" ] && python3 "$work/kit/stitch.py" "$out/$scenario" "$out/$scenario.mp4" "Before: ${BEFORE_LABEL:-main} ${before_sha:0:10}" "After: ${AFTER_LABEL:-this change} ${after_sha:0:10}" || rc=1
done
find "$out" -mindepth 2 -name "*.mp4" -delete
du -sh "$out"
[ $rc = 0 ] || echo "SOMETHING FAILED, see the output above"
ls -R "$out" | head -80
exit 0
