set -uo pipefail
mkdir -p target/saves; root=$PWD; . scripts/lib/cargo-path.sh; ardia_cargo_on_path cargo
CARGO_INCREMENTAL=0 cargo test --locked -p ardia-app --lib -- hosted_desktop session_end coordinator::quit > target/saves/tests.log 2>&1; t=$?
grep -E "^error|^ +--> crates|FAILED|panicked|test result|session_end::.* ok" target/saves/tests.log | head -60; echo "STEP tests $t"; [ "$t" = 0 ] || { tail -60 target/saves/tests.log; exit 1; }
lib=$(CARGO_INCREMENTAL=0 scripts/linux/build-gpui.sh app-lib --cpu x64 --profile ci-package --native --target-dir "$root/target/lab" 2> target/saves/build.log | tail -1); echo "STEP build $? $lib"; [ -f "$lib" ] || { tail -40 target/saves/build.log; exit 1; }
xz -T0 -3 -c "$lib" > target/saves/app.so.xz
bash lab/saves.sh extra 1 "$lib" extra.py 2>&1 | tee target/saves/extra-mine.log; echo "STEP extra ${PIPESTATUS[0]}"
