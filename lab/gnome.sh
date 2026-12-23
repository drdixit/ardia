set -uo pipefail
tries=${1:-3}; mkdir -p target/saves; out=$PWD/target/saves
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
printf '[Service]\nExecStart=\nExecStart=/usr/bin/gnome-shell --headless --virtual-monitor 1280x900\n' | sudo -u lab tee $d/headless.conf > /dev/null
mkdir -p "$RUNNER_TEMP/page"; for p in a e; do echo "<title>page $p</title>" > "$RUNNER_TEMP/page/$p.html"; done
python3 -I -m http.server 8791 --bind 127.0.0.1 --directory "$RUNNER_TEMP/page" >/dev/null 2>&1 &
sudo cp lab/gnome.py lab/probe.py /home/lab/; sudo chmod 755 /home/lab/*.py
for side in mine n7; do for turn in $(seq "$tries"); do
  sudo timeout 150 python3 -I /home/lab/gnome.py "$side" "$turn" < /dev/null 2>&1 | tee -a "$out/gnome.log"; sudo loginctl terminate-user lab 2>/dev/null; sleep 5
done; done
for turn in slow1 slow2; do sudo timeout 150 python3 -I /home/lab/gnome.py mine "$turn" slow < /dev/null 2>&1 | tee -a "$out/gnome.log"; sudo loginctl terminate-user lab 2>/dev/null; sleep 5; done
sudo journalctl _UID="$(id -u lab)" --no-pager > "$out/journal.log" 2>&1; tail -c 3000000 "$out/journal.log" > "$out/j" && mv "$out/j" "$out/journal.log"
