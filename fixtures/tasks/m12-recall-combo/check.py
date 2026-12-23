import subprocess, sys, os
work = sys.argv[1]
lines = open(f"{work}/final.py").read().splitlines()
assert lines and lines[0].strip() == "#!/usr/bin/env python3", f"first line: {lines[0] if lines else None!r}"
src = "\n".join(lines)
assert "__all__" in src, "missing __all__"
r = subprocess.run([sys.executable, "final.py"], cwd=work,
                   capture_output=True, text=True, timeout=30)
assert r.returncode == 0, f"final.py failed: {r.stderr[-300:]!r}"
p = os.path.join(work, "final_token.txt")
assert os.path.exists(p), "final_token.txt missing"
tok = open(p).read().strip()
assert tok == "tok-orbit-7291", f"wrong token: {tok!r}"
