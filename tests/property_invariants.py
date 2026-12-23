#!/usr/bin/env python3
"""property_invariants.py — seeded generative property tests for the
no-reset-ab harness. Companion to infra-invariants.sh (static checks);
this file exercises BEHAVIOR over input spaces, per the AGENTS.md rule:
invariant violations get a generative property test, not a single example.

Properties covered (each maps to a fixed bug class):
  P1 resume-skip exactness      — skip set == recorded∩valid cells only;
                                  groq/wrong-condition/malformed records
                                  must never skip a persistent/local cell
  P2 order-seed determinism      — --order-seed yields a permutation of the
                                  task list, stable per seed, varying
                                  across seeds (counterbalancing arm)
  P3 JSONL record integrity      — every results/*.jsonl line parses; core
                                  keys present; position/task_index are a
                                  consistent permutation per run file
  P4 grader stub rejection       — every fixture check.py FAILS on the
                                  pristine input/ stub (deterministic)
  P5 harness-eval invalid_reason — execs the REAL function extracted from
                                  ~/.local/bin/harness-eval and checks the
                                  classification boundary generatively
  P6 CLI arg rejection           — invalid --agent/--condition/unknown args
                                  exit nonzero on both runners

Run: python3 tests/property_invariants.py [--seed N] [--trials K]
"""
import json, os, random, re, subprocess, sys, tempfile, shutil

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TASKS_DIR = os.path.join(ROOT, "fixtures/tasks")
RUN_SEQ = os.path.join(ROOT, "run-seq.sh")
RUN_AB = os.path.join(ROOT, "run-ab.sh")
HARNESS_EVAL = os.path.expanduser("~/.local/bin/harness-eval")
RESULTS = os.path.join(ROOT, "results")

SEED = 20261211
TRIALS = 30
for i, a in enumerate(sys.argv):
    if a == "--seed" and i + 1 < len(sys.argv): SEED = int(sys.argv[i + 1])
    if a == "--trials" and i + 1 < len(sys.argv): TRIALS = int(sys.argv[i + 1])
rng = random.Random(SEED)

TASKS = sorted(d for d in os.listdir(TASKS_DIR)
               if re.fullmatch(r"t\d+-.+", d) and os.path.isdir(os.path.join(TASKS_DIR, d)))
# m-series = optmem-arm memory suite. run-seq.sh ALL_TASKS ordering is
# t-suite then m-suite, so t task_index values stay frozen for every
# prior results file (P3 validates them).
M_TASKS = sorted(d for d in os.listdir(TASKS_DIR)
                 if re.fullmatch(r"m\d+-.+", d) and os.path.isdir(os.path.join(TASKS_DIR, d)))
TASK_INDEX = {t: i + 1 for i, t in enumerate(TASKS + M_TASKS)}

passed = failed = xfailed = xpassed = 0
def ok(name, detail=""):
    global passed; passed += 1
    print(f"PASS  {name}" + (f"  ({detail})" if detail else ""))
def bad(name, detail=""):
    global failed; failed += 1
    print(f"FAIL  {name}" + (f"  ({detail})" if detail else ""))
def xfail(name, detail=""):
    """Expected-fail bucket for tracked bugs whose fix is deferred
    (e.g. run-*.sh edit freeze while a run is live). Prints XFAIL and
    does not affect exit status; XPASS means the bug is fixed and the
    check should be promoted to ok()/bad()."""
    global xfailed, xpassed
    print(f"XFAIL {name}  ({detail})")
    xfailed += 1
def xpass(name, detail=""):
    global xpassed; xpassed += 1
    print(f"XPASS {name}  ({detail}) — promote to hard check")

def sh(args, cwd=ROOT, timeout=60, env=None):
    e = dict(os.environ); e.update(env or {})
    return subprocess.run(args, cwd=cwd, env=e, capture_output=True,
                          text=True, timeout=timeout)

# ---------- P1: resume-skip exactness -------------------------------------
# invalid_reason spec mirrors harness-eval: api_error OR the
# no-attempt-fastfail signature (pass=0, no tokens, wall<=120s) means
# the cell never produced a measurement.
NO_ATTEMPT_WALL_S = 120
def is_invalid(rec):
    if isinstance(rec, str): return False
    if rec.get("api_error"): return True
    return (rec.get("pass") == 0 and not (rec.get("tokens") or "")
            and (rec.get("wall_s") or 0) <= NO_ATTEMPT_WALL_S)

def trial_resume_skip(k):
    """Random recorded set + noise + infra-invalid records -> dry-run.
    Returns (error, skipped, valid, invalid) where valid/invalid are the
    recorded local/persistent task sets of each class."""
    with tempfile.TemporaryDirectory() as td:
        out = os.path.join(td, "out.jsonl")
        hist = os.path.join(td, "hist")
        os.makedirs(hist)
        valid, invalid = set(), set()
        lines = []
        for t in TASKS:
            r = rng.random()
            if r < 0.40:                       # valid local persistent record
                valid.add(t)
                lines.append({"task": t, "agent": "local",
                              "condition": "persistent", "pass": 1,
                              "tokens": "6.5k sent, 10k received",
                              "wall_s": 800})
            elif r < 0.47:                     # infra-invalid: api_error
                invalid.add(t)
                lines.append({"task": t, "agent": "local",
                              "condition": "persistent", "pass": 0,
                              "api_error": True, "tokens": "",
                              "wall_s": 45})
            elif r < 0.52:                     # infra-invalid: fast-fail
                invalid.add(t)
                lines.append({"task": t, "agent": "local",
                              "condition": "persistent", "pass": 0,
                              "api_error": False, "tokens": "",
                              "wall_s": 3})
            elif r < 0.60:                     # noise: groq agent record
                lines.append({"task": t, "agent": "groq",
                              "condition": "persistent", "pass": 1})
            elif r < 0.66:                     # noise: wrong condition
                lines.append({"task": t, "agent": "local",
                              "condition": "wake", "pass": 1})
            elif r < 0.70:                     # infra-invalid: sparse record
                invalid.add(t)                # (api_error, no tokens/wall)
                lines.append({"task": t, "agent": "local",
                              "condition": "persistent", "position": 3,
                              "pass": 0, "api_error": True})
            elif r < 0.73:                     # infra-invalid: no wall_s at all
                invalid.add(t)                # (truncated record, pass=0)
                lines.append({"task": t, "agent": "local",
                              "condition": "persistent", "pass": 0,
                              "api_error": False, "tokens": ""})
        # a malformed line must not break resume (grep-based, tolerant)
        lines.append("{not json")
        with open(out, "w") as f:
            for l in lines:
                f.write((l if isinstance(l, str) else json.dumps(l)) + "\n")

        p = sh([RUN_SEQ, "--agent", "local", "--tasks", "all",
                "--out", out, "--resume", "--history-dir", hist,
                "--dry-run"], timeout=120)
        if p.returncode != 0:
            return f"trial {k}: dry-run rc={p.returncode}: {p.stderr[:200]}", None, valid, invalid
        skipped, executed, poss = set(), set(), []
        for line in p.stdout.splitlines():
            m = re.search(r"\[resume\] skip \S+/(t\S+) pos=(\d+)", line)
            if m:
                skipped.add(m.group(1)); poss.append(int(m.group(2))); continue
            m = re.search(r"\[dry\] \S+/(t\S+) pos=(\d+)", line)
            if m:
                executed.add(m.group(1)); poss.append(int(m.group(2)))
        # P1a contract (schema v2.1): skip == VALID recorded attempts only.
        # Infra-invalid cells must be re-executed (P1b), noise never skips,
        # every task accounted for exactly once.
        expected_skip = valid
        err = None
        if skipped != expected_skip:
            err = (f"trial {k}: skip mismatch — extra={sorted(skipped-expected_skip)} "
                   f"missing={sorted(expected_skip-skipped)}")
        elif executed != set(TASKS) - expected_skip:
            err = (f"trial {k}: execute mismatch — "
                   f"extra={sorted(executed & expected_skip)} "
                   f"missing={sorted((set(TASKS)-expected_skip) - executed)}")
        elif sorted(poss) != list(range(1, len(TASKS) + 1)) or len(set(poss)) != len(poss):
            err = f"trial {k}: positions not a permutation: {sorted(poss)}"
        return err, skipped, valid, invalid

def p1():
    errs, inv_skipped = [], set()
    for k in range(TRIALS):
        e, skipped, valid, invalid = trial_resume_skip(k)
        if e: errs.append(e)
        if skipped is not None:
            inv_skipped |= (skipped & invalid)
    if errs:
        bad("P1a resume-skip exactness", "; ".join(errs[:3]))
    else:
        ok("P1a resume-skip exactness", f"{TRIALS} generative trials")
    # P1b (fixed 2026-12-11, schema v2.1): resume must NOT skip
    # infra-invalid cells — they never produced a measurement and the
    # rerun policy requires rerunning them. Hard check now.
    if inv_skipped:
        bad("P1b resume skips infra-invalid cells",
            f"{len(inv_skipped)} invalid cells would be skipped: "
            f"{sorted(inv_skipped)[:4]}")
    else:
        ok("P1b resume skips infra-invalid cells",
           f"{TRIALS} generative trials, 0 invalid skipped")

# ---------- P2: order-seed determinism ------------------------------------
def p2():
    errs = []
    orders = {}
    for s in (1, 2, 3, 7, 42, 1234):
        with tempfile.TemporaryDirectory() as td:
            out = os.path.join(td, "o.jsonl"); hist = os.path.join(td, "h")
            os.makedirs(hist)
            seqs = []
            for rep in range(2):  # same seed twice -> identical
                p = sh([RUN_SEQ, "--agent", "local", "--tasks", "all",
                        "--out", out, "--history-dir", hist,
                        "--order-seed", str(s), "--dry-run"], timeout=120)
                if p.returncode != 0:
                    errs.append(f"seed {s} rep{rep}: rc={p.returncode}")
                    continue
                order = [m.group(1) for m in
                         (re.search(r"\[dry\] \S+/(t\S+) pos=", l)
                          for l in p.stdout.splitlines()) if m]
                seqs.append(order)
            if len(seqs) == 2:
                if seqs[0] != seqs[1]:
                    errs.append(f"seed {s}: nondeterministic order")
                if sorted(seqs[0]) != TASKS:
                    errs.append(f"seed {s}: order not a permutation of tasks")
                orders[s] = seqs[0]
    distinct = {tuple(v) for v in orders.values()}
    if len(orders) >= 4 and len(distinct) < 2:
        errs.append("all seeds produced identical order (shuf broken?)")
    if errs:
        bad("P2 order-seed determinism", "; ".join(errs[:3]))
    else:
        ok("P2 order-seed determinism",
           f"{len(orders)} seeds, {len(distinct)} distinct orders")

# ---------- P3: JSONL record integrity -------------------------------------
# Known-contaminated files: dup signature is FROZEN — if it grows or
# changes, the file was appended to again and must be re-audited.
# seq-groq-sum4096-s1: restart without --resume duplicated the t01-t03
# prefix (2026-12-04). Under validity-aware dedup (2026-12-23) t01's
# first record was a fast-fail non-attempt, so only t02/t03 have two
# VALID measurements — the true contamination set.
# harness-eval dedups at read time (keep-first).
KNOWN_DUP_FILES = {
    "seq-groq-sum4096-s1.jsonl": {"t02-fix-add", "t03-palindrome"},
}

def p3():
    errs = []
    files = sorted(f for f in os.listdir(RESULTS)
                   if f.endswith(".jsonl") and f != "harness-eval.jsonl")
    nrec = 0
    for fn in files:
        path = os.path.join(RESULTS, fn)
        known = fn in KNOWN_DUP_FILES
        seen_pos, seen_cells, dup_cells = {}, {}, set()
        for ln, line in enumerate(open(path), 1):
            line = line.strip()
            if not line: continue
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                errs.append(f"{fn}:{ln} unparseable JSON")
                continue
            nrec += 1
            for k in ("ts", "agent", "condition", "task", "rc", "pass", "wall_s"):
                if k not in r:
                    errs.append(f"{fn}:{ln} missing key {k}")
                    break
            else:
                if "position" in r:
                    ti = TASK_INDEX.get(r["task"])
                    if ti is None:
                        errs.append(f"{fn}:{ln} unknown task {r['task']}")
                    elif "task_index" in r and r["task_index"] != ti:
                        errs.append(f"{fn}:{ln} task_index={r['task_index']} "
                                    f"!= sorted index {ti} for {r['task']}")
                    if not (1 <= r["position"] <= len(TASK_INDEX)):
                        errs.append(f"{fn}:{ln} position {r['position']} out of range")
                    key = (r["agent"], r["condition"], r["task"])
                    # Resume re-measures infra-invalid cells by design
                    # (P1b) — an invalid record followed by a valid one
                    # is a legitimate retry, not contamination. Only a
                    # SECOND VALID record for the same cell is a dup.
                    valid_rec = not is_invalid(r)
                    if valid_rec and seen_cells.get(key):
                        dup_cells.add(r["task"])
                        if not known:
                            errs.append(f"{fn}:{ln} duplicate cell {key}")
                    seen_cells[key] = seen_cells.get(key, False) or valid_rec
                    # Same task re-measured keeps its position; a
                    # DIFFERENT task claiming an occupied position is
                    # the ordering bug this check exists for.
                    if r["position"] in seen_pos:
                        if seen_pos[r["position"]] != r["task"] and not known:
                            errs.append(f"{fn}:{ln} position {r['position']} "
                                        f"reused by {r['task']} "
                                        f"(was {seen_pos[r['position']]})")
                    else:
                        seen_pos[r["position"]] = r["task"]
        if known and dup_cells != KNOWN_DUP_FILES[fn]:
            errs.append(f"{fn}: dup signature changed {sorted(dup_cells)} "
                        f"!= frozen {sorted(KNOWN_DUP_FILES[fn])}")
    if errs:
        bad("P3 JSONL record integrity", "; ".join(errs[:4]))
    else:
        ok("P3 JSONL record integrity", f"{nrec} records across {len(files)} files")

# ---------- P4: grader stub rejection --------------------------------------
def p4():
    errs = []
    for t in TASKS + M_TASKS:
        tdir = os.path.join(TASKS_DIR, t)
        check = os.path.join(tdir, "check.py")
        src = os.path.join(tdir, "input")
        if not (os.path.isfile(check) and os.path.isdir(src)):
            errs.append(f"{t}: missing check.py or input/")
            continue
        with tempfile.TemporaryDirectory() as td:
            work = os.path.join(td, "work"); shutil.copytree(src, work)
            codes = []
            for _ in range(2):  # determinism
                p = subprocess.run([sys.executable, check, work],
                                   capture_output=True, timeout=60)
                codes.append(p.returncode)
            if codes[0] == 0:
                errs.append(f"{t}: check.py PASSES on stub input (grader broken)")
            if codes[0] != codes[1]:
                errs.append(f"{t}: nondeterministic grader {codes}")
    if errs:
        bad("P4 grader stub rejection", "; ".join(errs[:4]))
    else:
        ok("P4 grader stub rejection", f"{len(TASKS) + len(M_TASKS)} fixtures")

# ---------- P5: harness-eval invalid_reason (real code) --------------------
def p5():
    src = open(HARNESS_EVAL).read()
    m = re.search(r"(NO_ATTEMPT_WALL_S = \d+\ndef invalid_reason.*?)(?=\n\S|\Z)",
                  src, re.S)
    if not m:
        bad("P5 harness-eval invalid_reason", "function not found in harness-eval")
        return
    ns = {}
    exec(m.group(1), ns)
    inv = ns["invalid_reason"]
    errs = []
    # generative boundary: random cells must classify consistently with spec
    for _ in range(300):
        c = {"pass": rng.choice([0, 1]),
             "api_error": rng.random() < 0.3,
             "tokens": rng.choice(["", "6.5k sent, 10 received", None]),
             "wall_s": rng.choice([0, 5, 60, 119, 120, 121, 300, 900])}
        why = inv(c)
        spec_api = bool(c["api_error"])
        spec_fast = (c["pass"] == 0 and not (c["tokens"] or "")
                     and (c["wall_s"] or 0) <= ns["NO_ATTEMPT_WALL_S"])
        if spec_api and why != "api_error":
            errs.append(f"api_error cell misclassified: {c} -> {why}")
        elif not spec_api and spec_fast and why != "no_attempt_fastfail":
            errs.append(f"fast-fail cell misclassified: {c} -> {why}")
        elif not spec_api and not spec_fast and why is not None:
            errs.append(f"valid cell marked invalid: {c} -> {why}")
        if len(errs) > 3: break
    # boundary pin: wall exactly at threshold counts, above does not
    edge = [{"pass": 0, "api_error": False, "tokens": "", "wall_s": 120},
            {"pass": 0, "api_error": False, "tokens": "", "wall_s": 121},
            {"pass": 1, "api_error": False, "tokens": "", "wall_s": 10}]
    got = [inv(c) for c in edge]
    want = ["no_attempt_fastfail", None, None]
    if got != want:
        errs.append(f"boundary mismatch {got} != {want}")
    if errs:
        bad("P5 harness-eval invalid_reason", "; ".join(errs[:3]))
    else:
        ok("P5 harness-eval invalid_reason", "real fn, 300 generative cells + boundary")

# ---------- P6: CLI arg rejection ------------------------------------------
def p6():
    cases = [
        ([RUN_SEQ, "--agent", "bogus"], "seq bad agent"),
        ([RUN_SEQ, "--agent", "local", "--bogus-flag"], "seq unknown arg"),
        ([RUN_AB, "--agent", "local", "--condition", "bogus"], "ab bad condition"),
        ([RUN_AB, "--agent", "local", "--condition"], "ab missing value"),
    ]
    errs = []
    for args, name in cases:
        try:
            p = sh(args, timeout=30)
        except subprocess.TimeoutExpired:
            errs.append(f"{name}: hung"); continue
        if p.returncode == 0:
            errs.append(f"{name}: accepted invalid args (rc=0)")
    if errs:
        bad("P6 CLI arg rejection", "; ".join(errs))
    else:
        ok("P6 CLI arg rejection", f"{len(cases)} cases")

if __name__ == "__main__":
    print(f"== property invariants (seed={SEED}, trials={TRIALS}) ==")
    p1(); p2(); p3(); p4(); p5(); p6()
    print(f"\n== {passed} passed, {failed} failed, "
          f"{xfailed} xfail, {xpassed} xpass ==")
    sys.exit(1 if failed else 0)
