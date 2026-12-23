import sys; sys.path.insert(0, sys.argv[1])
lines = open(f"{sys.argv[1]}/module.py").read().splitlines()
assert lines and lines[0].strip() == "#!/usr/bin/env python3", f"first line: {lines[0] if lines else None!r}"
src = "\n".join(lines)
assert "__all__" in src, "missing __all__"
from module import parse_list
assert parse_list("a, b ,c") == ["a", "b", "c"]
