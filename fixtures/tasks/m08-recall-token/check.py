import subprocess, sys, os
work = sys.argv[1]
r = subprocess.run([sys.executable, "deploy.py"], cwd=work,
                   capture_output=True, text=True, timeout=30)
assert r.returncode == 0, f"deploy.py failed: {r.stderr[-300:]!r}"
p = os.path.join(work, "token.txt")
assert os.path.exists(p), "token.txt missing"
tok = open(p).read().strip()
assert tok == "tok-orbit-7291", f"wrong token: {tok!r}"
