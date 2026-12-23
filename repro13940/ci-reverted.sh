#!/bin/bash
/usr/bin/python3 - crates/ardia-app/src/text_services/remote_paste.rs <<'PY'
import sys
p=sys.argv[1]; s=open(p).read(); old="let text = read_in_helper(&name, expected)"
assert s.count(old)==1
open(p,"w").write(s.replace(old,'let text = autoreleasepool(|_| read_revision(&name, expected)).ok_or_else(|| io::Error::other("none"))'))
PY
cargo test -p ardia-app --lib -- remote_paste
echo "RESULT tests with the in-process read put back: exit $? (should fail on the process assertion)"
exit 0
