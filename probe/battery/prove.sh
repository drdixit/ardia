#!/usr/bin/env bash
set -u
os=${1:?ubuntu or windows}; PYTHON=""
for name in python3 python; do "$name" -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null && { PYTHON=$name; break; }; done
[ -n "$PYTHON" ] || { echo "no Python 3"; exit 3; }
P=crates/ardia-app/src/system_state L=crates/ardia-app/src/tab_lifecycle
mkdir -p target/proof; count=0 bad=0
errors() { awk '/^(error|warning)/ {on = /^error/ || /unused|never used|clippy::/} /^(test |running |    (Checking|Compiling|Finished))/ {on=0} on' out.log | head -400; }
tests() { cargo test --locked -p ardia-app --lib -- system_state tab_lifecycle telemetry_events counted::guard held_clock_tests > out.log 2>&1; }
said() { awk '/panicked at/ {left=9} left>0 && !/^note:|^stack backtrace|^ +[0-9]+: |^$/ {print "    " $0} left>0 {left--}' out.log | head -60; }
keep() { count=$((count + 1)); cp out.log "target/proof/$1-$(printf %02d "$count").log"; }
mutate() { "$PYTHON" -I - "$@" <<'PY'
import sys
p,a,b=sys.argv[1:4]; s=open(p,encoding="utf8").read(); a=a.encode().decode("unicode_escape"); b=b.encode().decode("unicode_escape")
if s.count(a)!=1: sys.exit(f"{p} has {s.count(a)} of {a!r}")
open(p,"w",encoding="utf8",newline="\n").write(s.replace(a,b))
PY
}
whole() {
  echo "=== $1: clippy"; cargo clippy --locked --no-deps -p ardia-app --all-targets --keep-going -- -D warnings > out.log 2>&1; local c=$?
  [ $c = 0 ] || { bad=1; errors; }; keep "$1-clippy"; echo "exit $c (wanted 0)"
  echo "=== $1: tests"; tests; c=$?; grep -E "^test result|FAILED|^error" out.log | head -30; [ $c = 0 ] || { bad=1; said; errors; }; keep "$1"; echo "exit $c (wanted 0)"
}
undo() {
  local name=$1 test=$2; shift 2
  echo "=== undone: $name"
  while [ $# -ge 3 ]; do mutate "$1" "$2" "$3" || { bad=1; echo "THE CODE ISN'T AS EXPECTED"; git checkout -q crates; return; }; shift 3; done
  tests; local c=$?; grep -E "^test .*FAILED|^test result" out.log | sort -u | head -12; echo "--- messages"; said; keep undone
  if grep -q "could not compile" out.log; then bad=1; echo "DID NOT COMPILE"; errors
  elif [ $c != 0 ] && grep -qE "^test .*$test \.\.\. FAILED" out.log; then echo "THE NAMED TEST FAILED: $test"
  else bad=1; echo "THE NAMED TEST DID NOT FAIL: $test"; fi
  git checkout -q crates
}
whole version
for test in a_late_first_reading_reloads_recent_tabs_once_and_never_on_battery a_worker_that_cannot_start_is_tried_again_by_one_timer_until_it_can a_waiting_repeat_asks_nothing_once_a_worker_took_the_request held_work_runs_in_order_and_only_when_its_time_has_come; do
  grep -E "^test .*$test \.\.\. ok" out.log || { bad=1; echo "NOT PASSED  $test"; }
done
echo "##### THE VERSION: $([ $bad = 0 ] && echo works || echo FAILED)"
if [ $bad = 0 ]; then
late=a_late_first_reading_reloads_recent_tabs_once_and_never_on_battery
undo "NEW a late reading brings no reload" $late \
  $L/power_reading.rs '            self.bridge.lock().lifecycle.reload_waits_for_power = Some(launched_at);\n' ''
undo "NEW a tick that comes first loses the reload" $late \
  $L/power_reading.rs '            if let Some(known) = book.system.as_mut().filter(|known| known.power_unread) {\n                *known = known.with_power_of(system);\n            }\n' '            let Some(known) = book.system.as_mut().filter(|known| known.power_unread) else {\n                return;\n            };\n            *known = known.with_power_of(system);\n'
again=a_worker_that_cannot_start_is_tried_again_by_one_timer_until_it_can
undo "NEW nobody asks again when no worker starts" $again \
  $P/mod.rs 'if !self.repeat_waits.swap(true, Ordering::SeqCst) {' 'if false {'
undo "NEW every failed start adds a repeat" $again \
  $P/mod.rs 'if !self.repeat_waits.swap(true, Ordering::SeqCst) {' 'if self.repeat_waits.swap(true, Ordering::SeqCst) || true {'
undo "NEW without change notices a second repeat is added" $again \
  $P/mod.rs 'self.repeat_waits.store(!notified, Ordering::SeqCst);' 'self.repeat_waits.store(false, Ordering::SeqCst);'
undo "NEW a failed start during the sign-up adds a second repeat" $again \
  $P/mod.rs '            self.repeat_waits.store(true, Ordering::SeqCst);\n' ''
undo "NEW the repeat asks although a worker took the request" a_waiting_repeat_asks_nothing_once_a_worker_took_the_request \
  $P/mod.rs 'if self.power_asked.load(Ordering::SeqCst) {\n                        self.ask_for_power();' 'if true {\n                        self.ask_for_power();'
asks=asking_for_power_never_reads_on_the_callers_thread_and_ends_in_one_more_reading
undo "OLD whoever asks reads the battery" $asks \
  $P/mod.rs '        let counting = crate::counted::token();' '        self.read_power_while_asked();\n        let counting = crate::counted::token();'
undo "OLD a request during a reading is lost" $asks \
  $P/mod.rs '        self.power_asked.store(true, Ordering::SeqCst);\n        if self.power_being_read.swap(true, Ordering::SeqCst) {\n            return;\n        }' '        if self.power_being_read.swap(true, Ordering::SeqCst) {\n            return;\n        }\n        self.power_asked.store(true, Ordering::SeqCst);'
undo "OLD the first reading isn't taken over at once" a_power_reading_is_taken_over_at_once_and_only_later_changes_are_announced \
  $L/power_reading.rs 'coordinator.post(move |coordinator| coordinator.take_over_first_power(system));' 'let _ = (coordinator, AppCoordinator::take_over_first_power as fn(&AppCoordinator, SystemState));'
undo "OLD the first reading is announced when it is taken over" a_power_reading_is_taken_over_at_once_and_only_later_changes_are_announced \
  $L/power_reading.rs 'self.update_battery_saver(false, false);' 'self.update_battery_saver(true, false);'
undo "OLD the reading thread doesn't carry the consent" every_continuation_in_ardia_app_counts_under_the_consent_it_began_under \
  $P/mod.rs 'crate::counted::thread_under("ardia-power-read", counting, move || {' 'std::thread::Builder::new().name("ardia-power-read".into()).spawn(move || {\n                let _ = counting;'
fi
if [ $bad = 0 ]; then echo "BATTERY PROOF passed"; else echo "BATTERY PROOF FAILED"; exit 1; fi
