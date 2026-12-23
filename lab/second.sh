set -uo pipefail
mkdir -p target/saves; root=$PWD; . scripts/lib/cargo-path.sh; ardia_cargo_on_path cargo
lib=$(CARGO_INCREMENTAL=0 scripts/linux/build-gpui.sh app-lib --cpu x64 --profile ci-package --native --target-dir "$root/target/lab" 2> target/saves/build.log | tail -1); echo "STEP build $? $lib"; [ -f "$lib" ] || { tail -40 target/saves/build.log; exit 1; }
xz -T0 -3 -c "$lib" > target/saves/app.so.xz
timeout 2400 bash lab/gnome.sh 3
