set -uo pipefail
bash lab/film.sh; echo "STEP film $?"; pkill -x openbox; pkill -f "http.server 8791"
timeout 1500 bash lab/gnome.sh 3; echo "STEP gnome-run $?"
