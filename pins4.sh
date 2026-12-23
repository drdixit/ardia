#!/bin/bash
set -euo pipefail
say() { grep -aE "^error|^warning: unused|^  *--> crates/|^test .*FAILED|^test result|panicked at|timed out|^  *(left|right):" | cut -c1-400 | head -60; }
source scripts/lib/runtime-shaders.sh
set_shader_flags ardia-app
A=(-p ardia-app ${shader_flags[@]+"${shader_flags[@]}"} --test integration)
b=$(mktemp); d=$(mktemp -d)
{ cargo test --locked -p ardia-sync --lib --no-run && cargo test --locked "${A[@]}" --no-run; } > "$b" 2>&1 || { grep -aE -A14 "^error" "$b" | head -110; echo STOPPED; exit 1; }
marks() { { cargo test --locked -p ardia-sync --lib pin_choices 2>&1 || true; } | say; }
app() { { cargo test --locked "${A[@]}" moved_pins 2>&1 || true; } | say; }
echo "== with the fix"; marks; app
{ cargo test --locked -p ardia-sync --lib 2>&1 || true; } | say
P=crates/ardia-sync/src/pin_choices.rs
cp $P $d/p; perl -0pi -e 's/ \|\| was_parked\(prev, group\)/ || (false \&\& was_parked(prev, group))/' $P
if cmp -s $P $d/p; then echo "NOT TAKEN OUT"; fi
echo "== a returning group counts as a move"; marks; app
echo finished
