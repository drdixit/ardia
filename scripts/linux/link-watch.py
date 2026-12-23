import json, os, sys, time
seen = {}
out = open(sys.argv[1], 'w', buffering=1)
while True:
    now = time.time()
    for name in os.listdir('/proc'):
        if not name.isdigit():
            continue
        pid = int(name)
        try:
            with open(f'/proc/{pid}/cmdline', 'rb') as handle:
                line = handle.read().decode('utf-8', 'replace').split('\0')[:-1]
            if not line or seen.get(pid) == line:
                continue
            with open(f'/proc/{pid}/stat') as handle:
                parent = int(handle.read().rsplit(') ', 1)[1].split()[1])
        except (OSError, IndexError, ValueError):
            continue
        seen[pid] = line
        if any('rdia' in part for part in line[:3]):
            out.write(json.dumps({'at': now, 'pid': pid, 'parent': parent, 'argv': line}) + '\n')
    time.sleep(0.004)
