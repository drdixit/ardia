set -uo pipefail
out=$PWD/target/film; mkdir -p "$out"
for v in 0.2.53-nightly.6 0.2.53-nightly.7; do n=Ardia-$v-windows-x64-setup.exe; u=https://github.com/ardia-browser/ardia/releases/download/v$v
  (curl -fsSL --retry 3 -O "$u/$n" && curl -fsSL --retry 3 -O "$u/$n.sha256" && sha256sum -c "$n.sha256") & done; wait
ls -la *-setup.exe || exit 1
pwsh -NoProfile -File lab/kills2.ps1 -Old "$(cygpath -w "$PWD/Ardia-0.2.53-nightly.7-windows-x64-setup.exe")" -New "$(cygpath -w "$PWD/Ardia-0.2.53-nightly.6-windows-x64-setup.exe")" -Out "$(cygpath -w "$out")"
echo "RESULT script $?"
