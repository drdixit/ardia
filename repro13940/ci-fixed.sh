#!/bin/bash
cargo test -p ardia-app --lib -- remote_paste pty::; tests=$?
echo "RESULT tests with the fix: exit $tests"
cargo clippy -p ardia-app --lib --tests -- -D warnings; lint=$?
echo "RESULT clippy: exit $lint"
[ $tests = 0 ] && [ $lint = 0 ]
