set -uo pipefail
for turn in 1 2 3; do
  bash scripts/linux/apt-install.sh gnome-shell gnome-session dbus-user-session python3-gi xdg-desktop-portal-gnome libgtk-3-0t64 libnss3 libxss1 libasound2t64 libgbm1 xz-utils > "$RUNNER_TEMP/first-apt.log" 2>&1 && command -v gnome-shell && break
  echo "NOTE GNOME install, turn $turn failed"; tail -4 "$RUNNER_TEMP/first-apt.log"
done
command -v gnome-shell || exit 1
timeout 1800 bash lab/gnome.sh 4; echo "STEP gnome-run $?"
