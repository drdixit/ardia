#!/bin/bash
cd "$(dirname "$0")"; id=dev.ardia.scratch.alert13940; app=$PWD/Alert.app; out=$1; mkdir -p "$app/Contents/MacOS" "$out"
[ -n "${GITHUB_ACTIONS:-}" ] || { echo "only on a throwaway CI Mac: it uses the system clipboard"; exit 1; }
clang -fobjc-arc -framework AppKit alert.m -o "$app/Contents/MacOS/Alert" || exit 1
printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleExecutable</key><string>Alert</string></dict></plist>' $id > "$app/Contents/Info.plist"
codesign -s - -f "$app"
for flag in no yes; do
  defaults write $id EnablePasteboardPrivacyDeveloperPreview -bool $flag
  for mode in background-worker background-helper key-main key-worker key-helper; do
    tccutil reset Pasteboard $id >/dev/null 2>&1
    printf 'from the phone' | pbcopy; log=$out/$flag-$mode.log; : > "$log"
    open -n "$app" --args $mode "$log"; sleep 3
    case $mode in key-*) osascript -e 'tell application "System Events" to keystroke "v" using command down' 2>&1;; esac
    sleep 6; screencapture -x "$out/$flag-$mode.png"
    grep -q answered "$log" || echo "ALERT-PROBE $mode no answer after 6 s" >> "$log"
    echo "preview=$flag"; cat "$log"; pkill -x Alert; sleep 1
  done
done
