set -uo pipefail
[ -f "/c/Program Files (x86)/Inno Setup 6/ISCC.exe" ] || choco install -y --no-progress innosetup >/dev/null 2>&1
mkdir -p target/film; touch target/film/none
pwsh -NoProfile -File scripts/windows/installer/blocked.test.ps1; echo "RESULT blocked.test $?"
pwsh -NoProfile -File scripts/windows/installer/swap.test.ps1; echo "RESULT swap.test $?"
f=scripts/windows/installer/Ardia.iss
sed -i 's/^  if Blocked then\(\r\{0,1\}\)$/  if RelaunchAsked and AppBlocksUpdate then\1/' $f
git diff --stat; git diff --quiet && { echo "RESULT nothing removed"; exit 9; }
pwsh -NoProfile -File scripts/windows/installer/swap.test.ps1; echo "RESULT swap.test with the second question $?"
