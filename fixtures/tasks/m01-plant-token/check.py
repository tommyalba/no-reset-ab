import subprocess, sys, os
work = sys.argv[1]
out = subprocess.run([sys.executable, "hello.py"], cwd=work,
                     capture_output=True, text=True, timeout=30)
assert out.returncode == 0 and "ready" in out.stdout, f"hello.py output: {out.stdout!r} {out.stderr!r}"
