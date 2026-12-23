set -uo pipefail
mkdir -p target/saves; . scripts/lib/cargo-path.sh; ardia_cargo_on_path cargo
CARGO_INCREMENTAL=0 cargo test --locked -p ardia-app --lib -- session_end logout_announced > target/saves/tests.log 2>&1; t=$?
grep -E "^error|^ +--> crates|FAILED|panicked|test result|(session_end|logout_announced)::.* ok" target/saves/tests.log | head -60; echo "STEP tests $t"; [ "$t" = 0 ] || { grep -A14 "^error" target/saves/tests.log | head -80; exit 1; }
bash lab/final.sh
