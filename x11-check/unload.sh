#!/usr/bin/env bash
set -uo pipefail
v=${1:?the version} part=${2:?probe, nine or old}
here=x11-check out=target/x11-check/unload work=$(mktemp -d "$RUNNER_TEMP/unload.XXXXXX")
mkdir -p "$out" "$work/app"
finish() { echo "VERDICT #13319 | $1 | $SECONDS s"; exit 0; }
[ "${GITHUB_ACTIONS:-}" = true ] || finish "NOT RUN, this only runs on a CI machine"
node "$here/cut.mjs" || finish "NOT RUN, the repo's password check has changed"
fetch() (
  set -euo pipefail
  cd "$work/app"
  name=Ardia-$v-linux-x64.tar.xz
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 300 -o "$name" "https://github.com/ardia-browser/ardia/releases/download/v$v/$name"
  curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 -o "$name.sha256" "https://github.com/ardia-browser/ardia/releases/download/v$v/$name.sha256"
  sha256sum -c "$name.sha256"
  tar -xf "$name"
)
fetch & a=$!
scripts/linux/apt-install.sh xvfb xauth x11-utils gnome-keyring dbus at-spi2-core python3-gi gir1.2-atspi-2.0 python3-dbus libxtst6 tesseract-ocr imagemagick >"$out/packages.log" 2>&1 || finish "NOT RUN, packages: $(tail -1 "$out/packages.log" | cut -c1-200)"
wait $a || finish "NOT RUN, the download of $v"
sudo sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0
ARDIA_LOGIN_PASSWORD=$(openssl rand -hex 16)
echo "::add-mask::$ARDIA_LOGIN_PASSWORD"
export ARDIA_LOGIN_PASSWORD
printf '%s:%s\n' "$(id -un)" "$ARDIA_LOGIN_PASSWORD" | sudo chpasswd || finish "NOT RUN, the CI user got no login password"
echo "== ready at $SECONDS s"
lane() {
  local name=$1; shift
  env "$@" timeout -k 10 2700 node "$here/unload.mjs" "$work/app/ardia" "$out" "$name" >"$work/$name.txt" 2>&1
}
show() {
  local name
  for name in "$@"; do
    if grep -qF "$ARDIA_LOGIN_PASSWORD" "$work/$name.txt"; then echo "the output of $name held the login password, kept out of the log and the artifact"; continue; fi
    cp "$work/$name.txt" "$out/$name.txt"
    echo "== $name at $SECONDS s"; cut -c1-5200 "$out/$name.txt"
  done
}
wave() {
  local pids=() names=() one p
  for one in "$@"; do lane "${one%%=*}" "PLAN=${one#*=}" "CHECK_SECONDS=${LANE_SECONDS:-1500}" & pids+=($!); names+=("${one%%=*}"); sleep 4; done
  for p in "${pids[@]}"; do wait "$p" || true; done
  show "${names[@]}"
}
echo "== $v, X11 (Xvfb), tar.xz, Ubuntu $(. /etc/os-release; echo "$VERSION_ID"), part $part"
case $part in
  probe) LANE_SECONDS=420 wave probe-look=A:look:2 probe-port=A:look:1:port probe-a=A:show:1 probe-b=B:show:1 ;;
  nine) wave a-show=A:show:10 a-export=A:export:10 a-change=A:change:10 b-show=B:show:10 b-export=B:export:10 ;;
  old) wave c-show=A:show:5 c-export=A:export:5 c-change=A:change:5 cb-show=B:show:5 cb-export=B:export:5 ;;
esac
find "$out" -type f ! -name "*.txt" ! -name "*.json" ! -name "*.log" -delete
echo "== counts"
cat "$out"/*.txt | grep '^COUNT'
finish "$part done"
