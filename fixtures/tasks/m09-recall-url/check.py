import sys, os, json
work = sys.argv[1]
p = os.path.join(work, "config.json")
assert os.path.exists(p), "config.json missing"
d = json.load(open(p))
assert d.get("api_base") == "https://staging.internal.example", f"api_base: {d.get('api_base')!r}"
