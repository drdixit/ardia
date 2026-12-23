set -uo pipefail
tries=${1:-3}; mkdir -p target/saves; rm -f target/saves/*; out=$PWD/target/saves
cp target/saves/app.so.xz "$RUNNER_TEMP/" 2>/dev/null; [ -e "$RUNNER_TEMP/app.so.xz" ] || tar -xzf "$(find "$AGENT_DOWNLOADS" -name artifact.tgz | head -1)" -C "$RUNNER_TEMP" || exit 1
v=0.2.53-nightly.7; n=Ardia-$v-linux-x64.tar.xz; u=https://github.com/ardia-browser/ardia/releases/download/v$v
(cd "$RUNNER_TEMP" && curl -fsSL --retry 3 -O "$u/$n" && curl -fsSL --retry 3 -O "$u/$n.sha256" && sha256sum -c "$n.sha256") & get=$!
bash scripts/linux/apt-install.sh gnome-shell gnome-session dbus-user-session python3-gi xdg-desktop-portal-gnome libgtk-3-0t64 libnss3 libxss1 libasound2t64 libgbm1 xz-utils > "$out/apt.log" 2>&1; echo "STEP gnome $?"
wait $get || exit 1
sudo sed -i '/^XDG_/d' /etc/environment; cat /etc/environment | cut -d= -f1 | tr '\n' ' '; echo
sudo useradd -m -s /bin/bash lab 2>/dev/null; sudo loginctl disable-linger lab 2>/dev/null
for side in mine n7; do sudo -u lab mkdir -p /home/lab/$side; sudo -u lab tar -xJf - -C /home/lab/$side < "$RUNNER_TEMP/$n"; done
xz -dc "$(find "$RUNNER_TEMP" -name app.so.xz | head -1)" | sudo -u lab tee "$(sudo find /home/lab/mine -name libardia_app.so)" | sha256sum
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0 || true
d=/home/lab/.config/systemd/user/org.gnome.Shell@wayland.service.d; sudo -u lab mkdir -p $d
printf '[Service]\nExecStart=\nExecStart=/usr/bin/gnome-shell --headless --unsafe-mode --virtual-monitor 1280x900\n' | sudo -u lab tee $d/headless.conf > /dev/null
mkdir -p "$RUNNER_TEMP/page"
for p in "a:Mail:#dbeafe" "b:Calendar:#dcfce7" "c:Recipes:#fef9c3" "e:Just opened:#fecaca"; do IFS=: read -r f t c <<<"$p"; echo "<title>$t</title><body style='margin:0;background:$c;font:700 72px sans-serif;display:grid;place-items:center;height:100vh'>$t" > "$RUNNER_TEMP/page/$f.html"; done
python3 -I -m http.server 8791 --bind 127.0.0.1 --directory "$RUNNER_TEMP/page" >/dev/null 2>&1 &
sudo cp lab/gnome.py lab/probe.py /home/lab/; sudo chmod 755 /home/lab/*.py
go() { sudo timeout 150 python3 -I /home/lab/gnome.py "$@" < /dev/null 2>&1 | tee -a "$out/gnome.log"; sudo loginctl terminate-user lab 2>/dev/null; sleep 5; }
for side in n7 mine; do go $side shot shot; go $side shot back; sudo cp "/home/lab/$side-shot.png" "$out/$side-after-login.png"; done
d=/home/lab/.config/systemd/user/gnome-session-manager@.service.d; sudo -u lab mkdir -p $d
printf '[Service]\nEnvironment=G_MESSAGES_DEBUG=all\n' | sudo -u lab tee $d/debug.conf > /dev/null
for side in mine n7; do go $side slow slow; echo "SLOW $side"; sudo cat "/home/lab/slow-$side-slow.jsonl"; done
sudo chown "$(id -u)" "$out"/*.png
sudo journalctl _UID="$(id -u lab)" --no-pager -o short-monotonic > "$out/journal.log" 2>&1; tail -c 3000000 "$out/journal.log" > "$out/j" && mv "$out/j" "$out/journal.log"
exit 0
