p='scripts/linux/smoke-gpui.mjs'; s=open(p).read()
a='        main: () => browserProcess({ browser, results }),\n'
assert s.count(a)==1
s=s.replace(a,a+'''        kill: (pid, name) => {
          for (const one of family ? family.pids() : []) {
            try {
              if (realpathSync(`/proc/${one}/exe`) !== realpathSync(browser)) continue;
              const text = readFileSync(`/proc/${one}/cmdline`, "latin1");
              if (!/(^|\\0)--type=/.test(text)) results.push(`OLDRULE ${one === pid ? "main" : "SECOND"} ${one} ${text.replaceAll("\\0", "<NUL>").slice(0, 400)}`);
            } catch {}
          }
          process.kill(pid, name);
        },
''')
open(p,'w').write(s)
