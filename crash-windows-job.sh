#!/bin/bash
set -uo pipefail
kit=$(mktemp -d); mv "${PWD:?}/crash-breaks.py" "$kit/"; mv "${PWD:?}/crash-windows-job.sh" "$kit/" 2>/dev/null || true
SECONDS=0; failed=""
cargo clippy --locked --no-deps -p ardia-state --all-targets -- -D warnings > "$kit/checks.txt" 2>&1; c=$?; [ $c = 0 ] || failed=" checks"
echo "CHECKS exit $c | $SECONDS s"; [ $c = 0 ] || grep -A12 "^error" "$kit/checks.txt" | head -80
cargo test -p ardia-state --lib -- crash_tests --nocapture > "$kit/crash.txt" 2>&1; t=$?; [ $t = 0 ] || failed="$failed crash"
echo "CRASH exit $t | $SECONDS s"; grep -E "^test |crash folders opened|^test result" "$kit/crash.txt"
[ $t = 0 ] || { grep -A12 "^error" "$kit/crash.txt" | head -60; grep -A14 "panicked" "$kit/crash.txt" | head -80; }
cargo test -p ardia-state > "$kit/all.txt" 2>&1; a=$?; [ $a = 0 ] || failed="$failed all"
echo "ALL exit $a | $SECONDS s"; grep -E "^test result|FAILED" "$kit/all.txt"
if [ $t = 0 ]; then python "$kit/crash-breaks.py"; b=$?; [ $b = 0 ] || failed="$failed breaks"; fi
echo "RESULT failed:${failed:- none} | $SECONDS s"; [ -z "$failed" ]
