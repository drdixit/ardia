set -uo pipefail
mkdir -p target/saves; out=$PWD/target/saves
bash scripts/linux/apt-install.sh gnome-shell gnome-session dbus-user-session xdg-desktop-portal-gnome xdg-desktop-portal-gtk python3-gi > "$out/apt-gnome.log" 2>&1; echo "NOTE gnome installed $?"
sudo sed -i '/^XDG_/d' /etc/environment; sudo useradd -m -s /bin/bash lab
unit() { local d=/home/lab/.config/systemd/user/$1.d; sudo -u lab mkdir -p "$d"; printf '[Service]\nExecStart=\nExecStart=%s\n' "$2" | sudo -u lab tee "$d/headless.conf" > /dev/null; }
unit org.gnome.Shell@wayland.service '/usr/bin/gnome-shell --headless --virtual-monitor 1280x900'
unit plasma-kwin_wayland.service '/usr/bin/kwin_wayland_wrapper --virtual --width 1280 --height 900'
sudo cp lab/probe.py lab/announce.py /home/lab/; sudo chmod 644 /home/lab/*.py
try() { sudo timeout 170 python3 -I /home/lab/announce.py "$@" < /dev/null 2>&1 | tee -a "$out/announce.log"; sudo loginctl terminate-user lab 2>/dev/null; sleep 4; }
for turn in 1 2; do
  try gnome none 0 gnome-session-quit
  for delay in 0 0.5 2 5; do try gnome portal $delay gnome-session-quit; try gnome gnome $delay gnome-session-quit; done
done
try gnome gnome 0.5 force; try gnome portal 0.5 force
bash scripts/linux/apt-install.sh plasma-workspace plasma-workspace-wayland kwin-wayland xdg-desktop-portal-kde libglib2.0-bin > "$out/apt-kde.log" 2>&1; echo "NOTE kde installed $?"
for turn in 1 2; do try kde none 0 plasma; try kde portal 0.5 plasma; try kde gnome 0.5 plasma; done
sudo journalctl _UID="$(id -u lab)" --no-pager 2>/dev/null | tail -c 2000000 > "$out/journal.log"; sudo tail -n 60 /home/lab/kde.log > "$out/kde.log"; sudo sh -c 'tail -n 20 /home/lab/*.err' > "$out/probe-errors.log" 2>&1
