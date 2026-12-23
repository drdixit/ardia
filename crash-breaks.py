import subprocess, sys
M="crates/ardia-state/src/persistence/mod.rs"; V="crates/ardia-state/src/store/save.rs"; F="crates/ardia-state/src/persistence/session.rs"
R="publish(&temp, &target, |from, to| fs::rename(from, to))?;"
breaks=[
 ("session.json is written in place",M,R,"fs::write(&target, bytes)?;"),
 ("session.json is removed before the rename",M,R,"let _ = fs::remove_file(&target);\n                "+R),
 ("the session is saved before the pin backup",V,"        let unchanged = revision","        let _ = files.write_session(&state.session_json(), now);\n        let unchanged = revision"),
 ("the new file isn't synced",M,"            file.write_all(bytes)?;\n            sync_file(&file, &temp)\n","            file.write_all(bytes)\n"),
 ("the folder isn't synced after the rename",M,R+"\n                sync_dir(&self.root)?;",R),
 ("the recovery file is removed first",F,"        write_primary(&self.dir","        let _ = self.dir.remove(RECOVERY_SESSION);\n        write_primary(&self.dir"),
]
def swap(p,a,b):
    t=open(p,encoding="utf-8",newline="").read()
    if "\r\n" in t: a,b=a.replace("\n","\r\n"),b.replace("\n","\r\n")
    assert a in t,(p,a); return t,t.replace(a,b,1)
for _,p,a,b in breaks: swap(p,a,b)
if "--check" in sys.argv: print(len(breaks),"match"); sys.exit()
missed=0
for name,p,a,b in breaks:
    old,new=swap(p,a,b); open(p,"w",encoding="utf-8",newline="").write(new)
    r=subprocess.run(["cargo","test","-p","ardia-state","--lib","--","crash_tests"],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,encoding="utf-8",errors="replace")
    open(p,"w",encoding="utf-8",newline="").write(old)
    failed=[l.split()[1].split("::")[-1] for l in r.stdout.splitlines() if l.startswith("test ") and l.rstrip().endswith("FAILED")]
    word="caught by %d"%len(failed) if failed else "MISSED" if "test result" in r.stdout else "DID NOT BUILD"
    if word=="DID NOT BUILD": print("\n".join(l[:200] for l in r.stdout.splitlines() if l.startswith("error"))[:900])
    missed+=not failed; print("BREAK |",name,"|",word,flush=True)
sys.exit(missed)
