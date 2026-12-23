#!/usr/bin/env python3
"""runner_contracts.py — executable contract tests for the 2026-12-23
smoke-loop incident class. Companion to infra-invariants.sh (static
greps) and property_invariants.py (generative); this file pins the
NEW failure-mode guards with mocked inputs — no live API calls.

Contracts under test:
  C1 preflight        — missing wrapper binary exits 3 BEFORE any cell
                        (the rc=127 "cloud-aider: No such file" class)
  C2 arm manifest     — <out>.manifest.json pins agent/wrapper/hist_cap/
                        order_seed/no_context/run_id/tasks_sha; drift
                        exits 4 unless --allow-arm-drift
  C3 record schema    — tokens is null (never "") when no Tokens:
                        trailer; model_attempted/infra_valid classify
                        api_error vs fast-fail correctly; no_context
                        recorded per cell
  C4 quota backoff    — quota_sleep.py distinguishes RPD (daily) from
                        TPM/RPM windows and honors provider retry-in

Run: python3 tests/runner_contracts.py
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RUN_SEQ = os.path.join(ROOT, "run-seq.sh")
QUOTA_SLEEP = os.path.join(ROOT, "quota_sleep.py")

passed = failed = 0
def ok(name, detail=""):
    global passed; passed += 1
    print(f"PASS  {name}" + (f"  ({detail})" if detail else ""))
def bad(name, detail=""):
    global failed; failed += 1
    print(f"FAIL  {name}" + (f"  ({detail})" if detail else ""))

def sh(args, env=None, timeout=60):
    e = dict(os.environ); e.update(env or {})
    return subprocess.run(args, env=e, capture_output=True,
                          text=True, timeout=timeout)

def tasks_sha(task_list):
    return hashlib.sha256(("\n".join(sorted(task_list)) + "\n").encode()
                          ).hexdigest()[:16]

def manifest_for(agent="groq", wrapper="cloud-aider --provider groq",
                 hist_cap="4096", order_seed=None, no_context=True,
                 run_id="run1", tasks=None):
    tasks = tasks or ["t01-fizzbuzz"]
    cur = {"agent": agent, "wrapper": wrapper, "hist_cap": hist_cap,
           "order_seed": order_seed, "no_context": no_context,
           "run_id": run_id, "tasks_sha": tasks_sha(tasks)}
    cur["config_hash"] = hashlib.sha256(
        json.dumps(cur, sort_keys=True).encode()).hexdigest()[:16]
    return cur

# ---------- C1: preflight -------------------------------------------------
def c1():
    with tempfile.TemporaryDirectory() as td:
        # stripped env: HOME points at empty dir so the run-seq.sh PATH
        # export resolves ~/.local/bin to nothing -> wrapper truly absent
        env = {"HOME": td, "PATH": "/usr/bin:/bin"}
        for agent, wrap in (("groq", "cloud-aider"), ("local", "local-aider")):
            p = subprocess.run(
                ["bash", RUN_SEQ, "--agent", agent, "--tasks", "t01-fizzbuzz",
                 "--out", os.path.join(td, "o.jsonl"), "--dry-run"],
                env=env, capture_output=True, text=True, timeout=60)
            if p.returncode == 3 and "PREFLIGHT FAIL" in p.stderr \
               and wrap in p.stderr:
                ok(f"C1 preflight exits 3 on missing {wrap}")
            else:
                bad(f"C1 preflight {agent}",
                    f"rc={p.returncode} stderr={p.stderr[:160]!r}")
    # positive control: normal env dry-run still works
    with tempfile.TemporaryDirectory() as td:
        p = sh([RUN_SEQ, "--agent", "groq", "--tasks", "t01-fizzbuzz",
                "--out", os.path.join(td, "o.jsonl"),
                "--history-dir", os.path.join(td, "h"), "--dry-run"])
        if p.returncode == 0 and "[dry]" in p.stdout:
            ok("C1 preflight passes with wrappers on PATH")
        else:
            bad("C1 preflight positive control",
                f"rc={p.returncode} out={p.stdout[:160]!r} err={p.stderr[:160]!r}")

# ---------- C2: arm manifest ----------------------------------------------
def c2():
    with tempfile.TemporaryDirectory() as td:
        out = os.path.join(td, "out.jsonl")
        hist = os.path.join(td, "run1")
        os.makedirs(hist)
        # one valid prior record so --resume has something to skip
        with open(out, "w") as f:
            f.write(json.dumps({"ts": "x", "agent": "groq",
                                "condition": "persistent",
                                "task": "t01-fizzbuzz", "position": 1,
                                "task_index": 1, "rc": 0, "pass": 1,
                                "wall_s": 300, "tokens": "1k sent, 2k received",
                                "api_error": False}) + "\n")
        man_path = out + ".manifest.json"

        def run(extra=()):
            return sh([RUN_SEQ, "--agent", "groq", "--resume",
                       "--tasks", "t01-fizzbuzz", "--hist-cap", "4096",
                       "--no-context", "--history-dir", hist,
                       "--out", out, "--dry-run", *extra], timeout=60)

        # matching manifest -> dry-run proceeds
        with open(man_path, "w") as f:
            json.dump(manifest_for(run_id="run1"), f)
        p = run()
        if p.returncode == 0:
            ok("C2 manifest match allows resume")
        else:
            bad("C2 manifest match", f"rc={p.returncode} err={p.stderr[:200]!r}")

        # drifted manifest (local arm) -> exit 4
        with open(man_path, "w") as f:
            json.dump(manifest_for(agent="local",
                                   wrapper="local-aider",
                                   no_context=False, run_id="run1"), f)
        p = run()
        if p.returncode == 4 and "ARM DRIFT" in p.stderr:
            ok("C2 arm drift refused (exit 4)")
        else:
            bad("C2 arm drift", f"rc={p.returncode} err={p.stderr[:200]!r}")

        # same drift + --allow-arm-drift -> proceeds
        p = run(["--allow-arm-drift"])
        if p.returncode == 0:
            ok("C2 --allow-arm-drift overrides")
        else:
            bad("C2 allow-drift", f"rc={p.returncode} err={p.stderr[:200]!r}")

        # no_context flip alone is drift (M0 vs M1 differ ONLY by this)
        with open(man_path, "w") as f:
            json.dump(manifest_for(run_id="run1", no_context=False), f)
        p = run()
        if p.returncode == 4:
            ok("C2 no_context flip detected as drift")
        else:
            bad("C2 no_context drift", f"rc={p.returncode}")

# ---------- C3: record schema (real writer, extracted) --------------------
def c3():
    src = open(RUN_SEQ).read()
    m = re.search(
        r"python3 - <<'PY'\n(import json, os\napierr = os\.environ"
        r"\[\"APIERR\"\].*?)\nPY\n", src, re.S)
    if not m:
        bad("C3 record writer", "heredoc block not found in run-seq.sh")
        return
    writer = m.group(1)

    def emit(env_extra, td):
        out = os.path.join(td, "rec.jsonl")
        env = {"TS": "2026-01-01T00:00:00+00:00", "AGENT": "groq",
               "TASK": "t01-fizzbuzz", "POS": "1", "TASK_INDEX": "1",
               "HIST_CAP": "4096", "ORDER_SEED": "", "NOCTX": "1",
               "RC": "0", "PASS": "0", "WALL": "0", "TOK": "",
               "APIERR": "false", "ERRKIND": "none", "CHECK": "tail",
               "HARNESS": "h", "WAKE": "w", "REPO": "r",
               "HIST_DIR": "/tmp/h", "OUT": out}
        env.update(env_extra)
        e = dict(os.environ); e.update(env)
        p = subprocess.run([sys.executable, "-c", writer], env=e,
                           capture_output=True, text=True, timeout=30)
        if p.returncode != 0:
            return None, p.stderr
        return json.loads(open(out).read().strip().splitlines()[-1]), None

    with tempfile.TemporaryDirectory() as td:
        # api_error rate_limit: tokens must be null, model attempted
        rec, err = emit({"APIERR": "true", "ERRKIND": "rate_limit",
                         "WALL": "83", "RC": "0"}, td)
        if rec and rec["tokens"] is None and rec["api_error"] is True \
           and rec["model_attempted"] is True and rec["infra_valid"] is False \
           and rec["error_kind"] == "rate_limit" and rec["no_context"] is True:
            ok("C3 api_error record: tokens=null, attempted, invalid")
        else:
            bad("C3 api_error record", f"rec={rec} err={err}")

        # rc=127 fast-fail: tokens null, NOT model_attempted
        rec, err = emit({"RC": "127", "WALL": "0", "PASS": "0"}, td)
        if rec and rec["tokens"] is None and rec["model_attempted"] is False \
           and rec["infra_valid"] is False:
            ok("C3 fast-fail record: tokens=null, not attempted")
        else:
            bad("C3 fast-fail record", f"rec={rec} err={err}")

        # valid cell: tokens string preserved
        rec, err = emit({"PASS": "1", "WALL": "800", "RC": "0",
                         "TOK": "6.5k sent, 10k received"}, td)
        if rec and rec["tokens"] == "6.5k sent, 10k received" \
           and rec["infra_valid"] is True and rec["model_attempted"] is True:
            ok("C3 valid record: tokens preserved, infra_valid")
        else:
            bad("C3 valid record", f"rec={rec} err={err}")

# ---------- C4: quota_sleep -----------------------------------------------
def write_log(tasks_dir, run_id, name, body, age_s=0):
    d = os.path.join(tasks_dir, "task-x")
    os.makedirs(d, exist_ok=True)
    p = os.path.join(d, name)
    with open(p, "w") as f:
        f.write(body)
    if age_s:
        old = time.time() - age_s
        os.utime(p, (old, old))
    return p

RPD_BODY = ('litellm.RateLimitError: GroqException - {"error":{"message":'
            '"Rate limit reached for model `openai/gpt-oss-120b` on requests '
            'per day (RPD): Limit 100, Used 100, Requested 1. Please try '
            'again in 14m24s. Need more tokens?"}}')
TPM_BODY = ('litellm.RateLimitError: GroqException - {"error":{"message":'
            '"Rate limit reached for model `openai/gpt-oss-120b` on tokens '
            'per minute (TPM): Limit 8000, Used 6029, Requested 4058. '
            'Please try again in 15.6525s."}}')

def c4():
    with tempfile.TemporaryDirectory() as td:
        tasks_dir = os.path.join(td, "tasks")
        hist = os.path.join(td, "seq-work", "testrun")
        os.makedirs(hist)
        env = dict(os.environ, QUOTA_TASKS_DIR=tasks_dir)

        def run():
            return subprocess.run(
                [sys.executable, QUOTA_SLEEP, hist, "600"],
                env=env, capture_output=True, text=True, timeout=30)

        # RPD daily exhaustion -> long sleep (> TPM scale), reason tagged
        write_log(tasks_dir, "testrun", "agent-groq-seq-testrun.log",
                  RPD_BODY)
        p = run()
        s = int(p.stdout.strip() or 0)
        if s > 900 and "RPD" in p.stderr:
            ok(f"C4 RPD exhaustion -> {s}s pause", p.stderr.strip()[:80])
        else:
            bad("C4 RPD", f"sleep={s} err={p.stderr[:120]!r}")

        # TPM rolling window -> short bounded sleep
        write_log(tasks_dir, "testrun", "agent-groq-seq-testrun.log",
                  TPM_BODY)
        p = run()
        s = int(p.stdout.strip() or 0)
        if 120 <= s <= 900 and "TPM" in p.stderr:
            ok(f"C4 TPM window -> {s}s sleep", p.stderr.strip()[:80])
        else:
            bad("C4 TPM", f"sleep={s} err={p.stderr[:120]!r}")

        # clean log -> default
        write_log(tasks_dir, "testrun", "agent-groq-seq-testrun.log",
                  "Tokens: 6.5k sent, 10k received\nall done\n")
        p = run()
        if p.stdout.strip() == "600":
            ok("C4 clean log -> default 600s")
        else:
            bad("C4 clean log", f"out={p.stdout!r}")

        # stale log (>6h) -> default even with RPD content
        write_log(tasks_dir, "testrun", "agent-groq-seq-testrun.log",
                  RPD_BODY, age_s=7 * 3600)
        p = run()
        if p.stdout.strip() == "600":
            ok("C4 stale log ignored -> default")
        else:
            bad("C4 stale log", f"out={p.stdout!r}")

        # no logs at all -> default
        with tempfile.TemporaryDirectory() as td2:
            tasks_dir2 = os.path.join(td2, "tasks")
            p = subprocess.run(
                [sys.executable, QUOTA_SLEEP,
                 os.path.join(td2, "seq-work", "nosuch"), "600"],
                env=dict(os.environ, QUOTA_TASKS_DIR=tasks_dir2),
                capture_output=True, text=True, timeout=30)
            if p.stdout.strip() == "600":
                ok("C4 missing logs -> default")
            else:
                bad("C4 missing logs", f"out={p.stdout!r}")

if __name__ == "__main__":
    print("== runner contracts (2026-12-23 incident class) ==")
    c1(); c2(); c3(); c4()
    print(f"\n== {passed} passed, {failed} failed ==")
    sys.exit(1 if failed else 0)
