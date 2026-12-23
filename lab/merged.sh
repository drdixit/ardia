set -uo pipefail
git log --oneline -3
pwsh -NoProfile -File scripts/windows/installer/blocked.test.ps1; echo "RESULT blocked.test $?"
pwsh -NoProfile -File scripts/windows/installer/swap.test.ps1; echo "RESULT swap.test $?"
bash lab/real.sh
