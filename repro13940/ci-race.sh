#!/bin/bash
cd "$(dirname "$0")"; out=$PWD/out; mkdir -p "$out"; sw_vers
[ "$1" = alert ] && { shift; ./alert.sh "$out" 2>&1 | tee "$out/alert.txt"; }
clang -fobjc-arc -O1 -framework AppKit repro.m -o repro || exit 1
while [ $# -gt 0 ]; do
  mode=$1 seconds=$2; shift 2
  for delay in 2 10; do ./repro $mode $seconds $delay 1000000; echo "END $mode delay=$delay seconds=$seconds exit=$?"; done
done 2>&1 | tee "$out/repro.txt"
exit 0
