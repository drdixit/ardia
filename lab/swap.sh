set -uo pipefail
[ -f "/c/Program Files (x86)/Inno Setup 6/ISCC.exe" ] || choco install -y --no-progress innosetup >/dev/null 2>&1
mkdir -p target/film
pwsh -NoProfile -File scripts/windows/installer/blocked.test.ps1; echo "RESULT blocked.test $?"
pwsh -NoProfile -File scripts/windows/installer/swap.test.ps1; echo "RESULT swap.test $?"
touch target/film/none
