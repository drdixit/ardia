set -uo pipefail
mkdir -p target/saves; . scripts/lib/cargo-path.sh; ardia_cargo_on_path cargo
f=crates/ardia-app/src/hosted_desktop/logout_announced.rs
try() { CARGO_INCREMENTAL=0 cargo test --locked -p ardia-app --lib -- session_end logout_announced > "target/saves/$1.log" 2>&1; echo "STEP $1 $?"; grep -E "^error|^ +--> crates|FAILED|panicked|test result|(session_end|logout_announced)::.* ok" "target/saves/$1.log" | head -60; }
try new
sed -i 's/ROOM_FOR_EVERY_PROGRAMS_SIGNALS: usize = 1024/ROOM_FOR_EVERY_PROGRAMS_SIGNALS: usize = 64/' "$f"; grep -n "usize = 64" "$f"
try old
exit 0
