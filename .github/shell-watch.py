# Temporary: does the watcher of a command on another computer get past `read` once its input closes?
import subprocess, os, tempfile
W = {
    "as written": "( read -r _ <&3; echo reached > reached )",
    "a shell of its own": "sh -c 'read -r _ <&3; echo reached > reached'",
}
for name, w in W.items():
    missed, runs, words, codes = 0, 0, set(), {}
    for _ in range(50):
        ps = []
        for i in range(16):
            d = tempfile.mkdtemp(prefix="heron-w")
            p = subprocess.Popen(["/bin/sh", "-c", "exec sh"], cwd=d, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env={"PATH": "/usr/bin:/bin", "HOME": d}, start_new_session=True)
            p.stdin.write(("{\nexec 3<&0 </dev/null\n%s &\nwait $!\necho $? > code\n}\n" % w).encode()); p.stdin.flush()
            ps.append((p, d))
        for p, d in ps:
            err = p.communicate()[1].decode(errors="replace").strip()
            runs += 1
            code = open(d + "/code").read().strip() if os.path.exists(d + "/code") else "none"
            codes[code] = codes.get(code, 0) + 1
            if not os.path.exists(d + "/reached"):
                missed += 1
                words.add(err[-200:])
    print(f"{name}: {missed} of {runs} never got past read; exit codes {codes}", list(words)[:2], flush=True)
