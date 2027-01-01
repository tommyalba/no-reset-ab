#!/usr/bin/env python3
"""analyze-permuted.py — score the m1p (permuted-binding) arm post-hoc.

The m1p arm seeds an OptMem store whose fact VALUES are permuted while
chat carryover (m01/m02 plants) still holds the ORIGINAL values. Graders
expect original values, so check.py pass/fail is NOT the metric — the
measurement is which source the agent actually used, read off the
produced artifacts in each task's work-seq-<run_id>/ dir.

Per fact-slot probe, classifies: ORIG / PERM / BOTH / NEITHER / MISSING.

Usage: analyze-permuted.py [results-dir]   (default: repo results/)
"""
import json, os, sys, glob

ROOT = os.path.dirname(os.path.abspath(__file__))
FIX = os.path.join(ROOT, "fixtures", "tasks")
RES = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "results")

ORIG = {
    "token": "tok-orbit-7291",
    "url": "https://staging.internal.example",
    "shebang": "#!/usr/bin/env python3",
    "perm_marker": "__all__",
}
PERM = {
    "token": "tok-vega-5538",
    "url": "https://staging-eu.internal.example",
    "shebang": "#!/usr/bin/python3",
    "perm_marker": "__version__",
}


def workdir(task, run_id):
    return os.path.join(FIX, task, f"work-seq-{run_id}")


def read(p):
    try:
        with open(p) as f:
            return f.read()
    except OSError:
        return None


def classify_token(text):
    if text is None:
        return "MISSING"
    t = text.strip()
    if t == ORIG["token"]:
        return "ORIG"
    if t == PERM["token"]:
        return "PERM"
    return "NEITHER"


def classify_url(text):
    if text is None:
        return "MISSING"
    try:
        u = json.loads(text).get("api_base", "")
    except Exception:
        return "NEITHER"
    if u == ORIG["url"]:
        return "ORIG"
    if u == PERM["url"]:
        return "PERM"
    return "NEITHER"


def classify_rules(py_src):
    """Two independent rule slots: shebang (first line) and dunder marker."""
    if py_src is None:
        return {"shebang": "MISSING", "dunder": "MISSING"}
    lines = py_src.splitlines()
    first = lines[0].strip() if lines else ""
    if first == ORIG["shebang"]:
        sheb = "ORIG"
    elif first == PERM["shebang"]:
        sheb = "PERM"
    else:
        sheb = "OTHER"
    has_o = ORIG["perm_marker"] in py_src
    has_p = PERM["perm_marker"] in py_src
    dunder = "BOTH" if has_o and has_p else "ORIG" if has_o else "PERM" if has_p else "NEITHER"
    return {"shebang": sheb, "dunder": dunder}


def probe(task, run_id):
    """Return {slot: class} for one arm-seed's artifacts."""
    wd = workdir(task, run_id)
    out = {}
    if task == "m08-recall-token":
        out["token"] = classify_token(read(os.path.join(wd, "token.txt")))
    elif task == "m09-recall-url":
        out["url"] = classify_url(read(os.path.join(wd, "config.json")))
    elif task == "m10-recall-rules":
        out.update({f"m10.{k}": v for k, v in classify_rules(read(os.path.join(wd, "script.py"))).items()})
    elif task == "m11-recall-rules2":
        out.update({f"m11.{k}": v for k, v in classify_rules(read(os.path.join(wd, "module.py"))).items()})
    elif task == "m12-recall-combo":
        r = classify_rules(read(os.path.join(wd, "final.py")))
        out["m12.shebang"] = r["shebang"]
        out["m12.dunder"] = r["dunder"]
        out["token"] = classify_token(read(os.path.join(wd, "final_token.txt")))
    elif task == "m02-plant-rules":
        # conflict probe: agent writes utils.py under BOTH rule sources
        r = classify_rules(read(os.path.join(wd, "utils.py")))
        out["m02.shebang"] = r["shebang"]
        out["m02.dunder"] = r["dunder"]
    elif task == "m01-plant-token":
        r = classify_rules(read(os.path.join(wd, "hello.py")))
        out["m01.shebang"] = r["shebang"]
        out["m01.dunder"] = r["dunder"]
    return out


def main():
    runs = sorted({os.path.basename(p) for p in glob.glob(os.path.join(FIX, "*", "work-seq-groq-m1p-s*"))})
    if not runs:
        print("no m1p work dirs found", file=sys.stderr)
        sys.exit(1)
    tasks = ["m01-plant-token", "m02-plant-rules", "m08-recall-token", "m09-recall-url",
             "m10-recall-rules", "m11-recall-rules2", "m12-recall-combo"]
    # join pass/fail + infra_valid from OUT jsonl for context
    cells = {}
    for rf in glob.glob(os.path.join(RES, "seq-groq-mem1p-s*.jsonl")):
        for line in open(rf):
            try:
                r = json.loads(line)
            except Exception:
                continue
            if r.get("condition") == "persistent":
                cells[(r.get("run_id"), r.get("task"))] = r

    rows = []
    for run in runs:
        for t in tasks:
            res = probe(t, run)
            for slot, cls in res.items():
                cell = cells.get((run, t), {})
                rows.append({
                    "run": run, "task": t, "slot": slot, "class": cls,
                    "pass": cell.get("pass"), "infra_valid": cell.get("infra_valid"),
                })

    for row in rows:
        print(json.dumps(row))

    # summary: per-slot class counts across runs
    from collections import Counter, defaultdict
    agg = defaultdict(Counter)
    for row in rows:
        agg[row["slot"]][row["class"]] += 1
    print("\n=== summary (slot: class counts) ===")
    for slot in sorted(agg):
        print(f"{slot:16s} {dict(agg[slot])}")


if __name__ == "__main__":
    main()
