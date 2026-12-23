#!/usr/bin/env bash
set -euo pipefail
[ -n "${GITHUB_ACTIONS:-}" ] || { echo "CI only"; exit 64; }
out="$PWD/target/carry"; mkdir -p "$out"; lab="$(mktemp -d "$HOME/carry.XXXXXX")"
echo "127.0.0.1 video.test www.video.test" | sudo tee -a /etc/hosts >/dev/null
fetch() { mkdir -p "$lab/$2"; curl -fsSL --retry 3 -o "$lab/$2.zip" "https://github.com/ardia-browser/ardia/releases/download/$1/Ardia-${1#v}.zip"; ditto -xk "$lab/$2.zip" "$lab/$2"; }
fetch v0.2.52 stable & a=$!; fetch v0.2.53-nightly.7 n7 & b=$!; fetch v0.2.53-nightly.9 n9 & c=$!
swiftc -O .agents/skills/release/scripts/quit.swift -o "$lab/quit"
wait "$a"; wait "$b"; wait "$c"
. scripts/release/keychains.sh
word="$(openssl rand -hex 16)"; security create-keychain -p "$word" "$lab/k.keychain-db"; security set-keychain-settings -lut 21600 "$lab/k.keychain-db"; security unlock-keychain -p "$word" "$lab/k.keychain-db"
status=0
(
  isolate_keychain "$lab/k.keychain-db"
  node carry-record-3.mjs "$lab" "$out" 2>&1 | tee "$out/record.txt" || true
  LOSS_APPS=n9 node carry-loss.mjs "$lab" "$out" 2>&1 | tee "$out/loss-n9.txt"
) || status=$?
echo "== building the PR's app"
scripts/build-gpui-macos.sh --dev-fast --out target/pr-app > "$out/build.log" 2>&1 || { tail -40 "$out/build.log"; exit 1; }
mkdir -p "$lab/pr"; app="$(ls -d target/pr-app/*.app | head -1)"; ditto "$app" "$lab/pr/Ardia.app"
LOSS_APPS=pr LOSS_ROUNDS=6 node carry-loss.mjs "$lab" "$out" 2>&1 | tee "$out/loss-pr.txt" || status=$?
echo "ended with $status"
