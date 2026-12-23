set -uo pipefail
[ -f "/c/Program Files (x86)/Inno Setup 6/ISCC.exe" ] || choco install -y --no-progress innosetup >/dev/null 2>&1
mkdir -p target/film; touch target/film/none
pwsh -NoProfile -File scripts/windows/installer/blocked.test.ps1; echo "RESULT blocked.test $?"
pwsh -NoProfile -File scripts/windows/installer/swap.test.ps1; echo "RESULT swap.test $?"
pwsh -NoProfile -File lab/byblock.ps1 -Out "$(cygpath -w "$PWD/target/film")"; echo "RESULT byblock $?"
git diff --quiet || echo "RESULT the tree was changed"
f=scripts/windows/installer/Ardia.iss
sed -i 's/^  if not Installing or SwapRefused or not RelaunchAsked or not VersionComplete then Exit;$/  Exit;/' $f
git diff --stat; git diff --quiet && { echo "RESULT nothing removed"; exit 9; }
pwsh -NoProfile -File scripts/windows/installer/swap.test.ps1; echo "RESULT swap.test without reopening $?"
