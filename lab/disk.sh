set -uo pipefail
out=$PWD/target/film; mkdir -p "$out" bins
v=0.2.53-nightly.7; n=Ardia-$v-windows-x64-setup.exe; u=https://github.com/ardia-browser/ardia/releases/download/v$v
curl -fsSL --retry 3 -O "$u/$n" && curl -fsSL --retry 3 -O "$u/$n.sha256" && sha256sum -c "$n.sha256" || exit 1
command -v zstd >/dev/null || { choco install -y zstandard --no-progress >/dev/null; export PATH="/c/ProgramData/chocolatey/bin:$PATH"; }
zstd -d -q "$(find "$AGENT_DOWNLOADS" -name 'ardia_app_host.dll.zst' | head -1)" -o bins/ardia_app_host.dll || exit 1
pwsh -NoProfile -File lab/disk.ps1 -Base "$(cygpath -w "$PWD/$n")" -Dll "$(cygpath -w "$PWD/bins/ardia_app_host.dll")" -Out "$(cygpath -w "$out")"; echo "RESULT script $?"
