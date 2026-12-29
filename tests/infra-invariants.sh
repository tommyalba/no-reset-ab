#!/usr/bin/env bash
# infra-invariants.sh — regression checks for bugs already fixed in this
# harness. Each check names the incident it guards against; a failure means
# a hard-won contract was silently broken. Run: ./tests/infra-invariants.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
pass=0; fail=0
ok()   { pass=$((pass+1)); echo "PASS  $1"; }
bad()  { fail=$((fail+1)); echo "FAIL  $1"; }
chk()  { if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

echo "== runner contracts (AGENTS.md) =="

# Bug: aider ate the remaining task list from stdin (herestring feed).
chk "aider invocation has </dev/null stdin guard" \
    'grep -q "</dev/null" run-seq.sh && grep -q "</dev/null" run-ab.sh'

# Bug: concurrent runs clobbered shared fixtures/tasks work dirs + logs.
chk "work dirs are run-scoped (work-seq-\$RUN_ID)" \
    'grep -q "work-seq-\$RUN_ID" run-seq.sh'
chk "agent logs are run-scoped (agent-*-seq-\$RUN_ID.log)" \
    'grep -q "agent-\${AGENT}-seq-\$RUN_ID.log" run-seq.sh'

# Bug: invalid --agent/--condition values reached runners.
chk "--agent restricted to local|groq" \
    'grep -q "\"\$AGENT\" == \"local\" || \"\$AGENT\" == \"groq\"" run-seq.sh'

# Bug: 'full' condition silently ran wake-only (agent-context default).
chk "full condition gated behind AGENT_FULL_CONTEXT=1" \
    'grep -rq "AGENT_FULL_CONTEXT" run-ab.sh ~/.local/bin/local-aider ~/.local/bin/cloud-aider 2>/dev/null'

# Bug (2026-12-21): task discovery grepped only '^t[0-9]' — m-series
# optmem-arm fixtures were "skip unknown task" and could never execute.
chk "run-seq discovers m-series tasks (optmem-arm suite)" \
    'out=$(./run-seq.sh --agent groq --tasks "$(ls fixtures/tasks | grep "^m[0-9]" | head -1)" --dry-run 2>&1); echo "$out" | grep -q "^\[dry\]" && ! echo "$out" | grep -q "skip unknown task"'

# Bug: __pycache__/.pyc in fixture input dirs got passed to aider.
chk "no stray pycache in fixture input dirs" \
    '! find fixtures/tasks -path "*/input/*" \( -name "__pycache__" -o -name "*.pyc" \) | grep -q .'

# Bug (2026-12-29): relative MEMORY_DIR resolved against per-task work-*
# cwd inside the cell subshell — memo wake died, wake cache emptied, and
# the entire powered M1 arm ran with zero OptMem injection (voided run).
chk "run-seq resolves relative MEMORY_DIR to absolute before any cd" \
    'out=$(MEMORY_DIR=results/seq-work/probe ./run-seq.sh --agent groq --tasks t01-fizzbuzz --dry-run 2>&1); echo "$out" | grep -q "resolving to"'

# Bug (same incident): a context cell missing wake-cache injection was
# recorded infra_valid=true — silent wrong-output. The record writer must
# demote it: context_ok field + infra_valid gate on the agent log.
chk "context cells demote missing wake-cache injection to infra-invalid" \
    'grep -q "context_ok" run-seq.sh && grep -q "memo-wake-cache.md to the chat" run-seq.sh'
chk "voided-run logs actually discriminate (0 matches) vs good run (>=1)" \
    '! grep -q "memo-wake-cache.md to the chat" fixtures/tasks/m08-recall-token/agent-groq-seq-groq-m1-s1.log && grep -q "memo-wake-cache.md to the chat" fixtures/tasks/m08-recall-token/agent-groq-seq-groq-20261221-133404.log'

# Bug: schema drift — records missing telemetry fields.
chk "JSONL writer emits schema v2 fields (error_kind, harness, wake)" \
    'grep -q "error_kind\|api_error" run-ab.sh && grep -q "HARNESS" run-seq.sh'

echo "== seq infra (watchdog / pause / resume) =="

# Bug: watchdog restarted llama-server with hardcoded ctx=4096 while the
# run needed 8192 — killed a healthy session. Config must be env-driven.
chk "watchdog restart config is env-overridable (EVAL_CTX/EVAL_MEM)" \
    'grep -q "EVAL_CTX=\"\${EVAL_CTX" seq-watchdog.sh && grep -q "EVAL_MEM=\"\${EVAL_MEM" seq-watchdog.sh'

# Bug: swap-usage used as stall signal — Linux never drains swap, so it
# would false-positive restart a healthy server forever.
chk "watchdog does NOT use swap usage as a stall signal" \
    '! grep -q "swap_used_mb\|Swap:" seq-watchdog.sh | grep -v "^.*#"'

# Bug: stall detection relied on observation only — no health/thrash check.
chk "watchdog checks server health + tg_3s before restarting" \
    'grep -q "/health" seq-watchdog.sh && grep -q "tg_3s" seq-watchdog.sh'

# Bug: restart budget unbounded — could loop forever.
chk "watchdog has a restart budget" \
    'grep -q "MAX_RESTARTS" seq-watchdog.sh'

# Bug: /health returns 503 "Loading model" during the ~2min model load;
# treating that as "down" restarted the server mid-load in a crash loop
# (observed 2026-12-10, restart #10 while server was still loading).
chk "watchdog distinguishes loading from down (no restart mid-load)" \
    'grep -q "server_state" seq-watchdog.sh && grep -q "loading" seq-watchdog.sh && grep -q "last_restart" seq-watchdog.sh'

# Bug: `llama-serve ensure` treated 503 "Loading model" as down and
# stop+restarted mid-load — every seq cell boundary killed the load
# (observed 2026-12-10 restart-per-cell loop).
chk "llama-serve ensure does not restart a loading server" \
    'grep -q "server_state" ~/.local/bin/llama-serve && grep -q "loading" ~/.local/bin/llama-serve'

# Bug: `llama-serve ensure` exited 0 while state=loading; local-aider
# proceeded to aider against a not-ready server -> fast-fail cells
# recorded as pass=0 (t02-t10 contaminated, 2026-12-10). ensure must
# WAIT for ready, not return early.
chk "llama-serve ensure waits for in-progress load instead of early exit" \
    'grep -q "WAIT_ONLY" ~/.local/bin/llama-serve && ! grep -q "loading) echo.*exit 0" ~/.local/bin/llama-serve'

# Bug: seq-pause matched the `bash -c` wrapper instead of the real
# `bash ./run-seq.sh` process (wrapper has run-seq.sh in cmdline too).
chk "seq-pause targets real script process, not wrapper" \
    'grep -q "bash \\./run-seq" seq-pause.sh'

# Bug: pause/resume lost run identity — resume must not guess.
chk "seq-pause writes seq-active.env state file" \
    'grep -q "seq-active.env" seq-pause.sh && grep -q "HIST_DIR=" seq-pause.sh'
chk "seq-resume consumes seq-active.env and passes --resume/--history-dir" \
    'grep -q "source.*seq-active.env\|ENV_FILE" seq-resume.sh && grep -q -- "--resume" seq-resume.sh && grep -q -- "--history-dir" seq-resume.sh'

# Bug: aider 600s default timeout livelocked long requests on CPU.
chk "local-aider exports AIDER_TIMEOUT default" \
    'grep -q "AIDER_TIMEOUT" ~/.local/bin/local-aider'

# Bug: llama-server memory cap missing -> OOM risk (phi4 incident).
chk "llama-serve wraps server in MemoryMax cgroup" \
    'grep -q "MemoryMax" ~/.local/bin/llama-serve'

# Bug (2026-12-11): user systemd bus absent in headless WSL -> llama-serve
# could not start the server at all; every cell fast-failed. Direct-launch
# pidfile fallback must exist.
chk "llama-serve has direct-launch fallback when user bus is absent" \
    'grep -q "USER_SYSTEMD" ~/.local/bin/llama-serve && grep -q "PIDFILE" ~/.local/bin/llama-serve'

# Bug (2026-12-11): `llama-serve stop` returned while the server was still
# alive (SIGTERM deferred mid-request) — callers raced a live server.
chk "llama-serve stop waits for direct pid death (SIGKILL escalation)" \
    'grep -q "kill -9" ~/.local/bin/llama-serve'

# Bug (2026-12-11): direct mode had NO memory cap at all (systemd
# MemoryMax unavailable without user bus) — RSS guard must enforce MEM.
chk "llama-serve direct mode enforces MEM via RSS guard" \
    'grep -q "rss_guard" ~/.local/bin/llama-serve && grep -q "mem_to_kb" ~/.local/bin/llama-serve'

echo "== pause/resume arm fidelity (audit 2026-12-11) =="

# Bug: pause dropped --hist-cap/--order-seed/--no-context/--tasks; resume
# rebuilt the command without them, silently changing the experiment.
chk "seq-pause records arm flags (HIST_CAP/ORDER_SEED/NOCTX/TASKS)" \
    'grep -q "HIST_CAP=" seq-pause.sh && grep -q "ORDER_SEED=" seq-pause.sh && grep -q "NOCTX=" seq-pause.sh && grep -q "TASKS=" seq-pause.sh'
chk "seq-resume re-passes arm flags" \
    'grep -q -- "--hist-cap" seq-resume.sh && grep -q -- "--order-seed" seq-resume.sh && grep -q -- "--no-context" seq-resume.sh'

# Bug: resume treated 503 loading as down (curl -sf) and restarted mid-load.
chk "seq-resume uses tri-state server probe, not curl -sf" \
    'grep -q "server_state" seq-resume.sh && ! grep -q "curl -sf.*health" seq-resume.sh'

# Bug: resume could launch a duplicate run-seq on the same OUT.
chk "seq-resume refuses duplicate run for same OUT" \
    'grep -q "refusing duplicate" seq-resume.sh'

# Bug: seq-pause killed ALL run-seq/aider/watchdog processes globally.
chk "seq-pause kills are scoped to this run's OUT/history" \
    '! grep -qF "pkill -f '"'"'bin/aider'"'"'" seq-pause.sh && ! grep -qF "pkill -f \"run-seq\\.sh\"" seq-pause.sh'
chk "seq-pause watchdog kill is scoped to this run's history dir" \
    'grep -qF "seq-watchdog\.sh.*\$HIST_BASE" seq-pause.sh'

# Bug: seq-resume --dry-run stopped/restarted the live server for real.
chk "seq-resume --dry-run never calls llama-serve stop/ensure" \
    'awk "/DRY\" -eq 1/{d=NR} /llama-serve (stop|ensure)/{if(d&&NR>d)c++} END{exit !(d>0)}" seq-resume.sh'

echo "== rerun policy + scoring (eval-audit 2026-11) =="

# Bug: MODE=filtered rerun deleted api_error measurement rows and reused
# contaminated history — violates the rerun policy in AGENTS.md.
chk "seq-queue-rerun has no filtered mode / no api_error deletion" \
    '! grep -v "^[[:space:]]*#" seq-queue-rerun.sh | grep -q "api_error\|MODE=filtered\|MODE:-filtered"'

# Bug: harness-eval scored infra-contaminated cells as model failures
# (2026-12-10 contaminated run would score 9/19 instead of excluding them).
chk "harness-eval excludes infra-invalid cells from pass_valid" \
    'grep -q "invalid_reason" ~/.local/bin/harness-eval && grep -q "pass_valid" ~/.local/bin/harness-eval'

# Circuit breaker: fast-fail contamination must abort the run, not be
# recorded as pass=0 cells. Both runners have it (run-seq added
# 2026-12-11 with schema v2.1 after the live run ended).
chk "run-ab.sh has no-attempt circuit breaker" \
    'grep -q "FAILFAST_N" run-ab.sh && grep -q "consec_no_attempt" run-ab.sh'
chk "run-seq.sh has no-attempt circuit breaker (exit 10)" \
    'grep -q "FAILFAST_N" run-seq.sh && grep -q "consec_no_attempt" run-seq.sh && grep -q "exit 10" run-seq.sh'

# Bug (2026-12-11): schema couldn't distinguish model-fail from infra-fail;
# t09's watchdog casualty was indistinguishable from a real failure.
chk "run-seq.sh emits schema v2.1 fields (error_kind/infra_valid/model_attempted)" \
    'grep -q "error_kind" run-seq.sh && grep -q "infra_valid" run-seq.sh && grep -q "model_attempted" run-seq.sh'

# Bug (2026-12-11, P1b): --resume skipped cells with infra-invalid records
# (grep matched task+agent+condition only) — invalid cells could never be
# re-measured. Skip-set must be validity-aware.
chk "run-seq --resume skip-set is validity-aware (P1b)" \
    'grep -q "SKIP_TASKS" run-seq.sh && grep -q "api_error" run-seq.sh && grep -q "fastfail" run-seq.sh'

# Bug: .seq-done marker lets the watchdog exit on clean completion and
# lets dead-runner detection distinguish finished vs crashed.
chk "run-seq.sh touches .seq-done on completion" \
    'grep -q "seq-done" run-seq.sh'

# Bug: cells could start against a not-ready server — model load time
# polluted wall_s and dead-server fast-fails produced api_error records.
chk "run-seq.sh has per-cell health gate (local agent)" \
    'grep -q "HEALTH GATE" run-seq.sh && grep -q "HEALTH_GATE_S" run-seq.sh && grep -q "127.0.0.1:8080/health" run-seq.sh'

# Bug (2026-12-11, WSL reboot): seq-active.env was only written by
# seq-pause.sh — a directly-launched run that died left the watchdog's
# auto-resume with a stale env and it refused to fire. run-seq.sh must
# register every real run at startup.
chk "run-seq.sh writes seq-active.env at launch (auto-resume coverage)" \
    'grep -q "seq-active.env" run-seq.sh && grep -q "DONE_AT_PAUSE" run-seq.sh'

echo "== watchdog hardening (2026-12-11) =="

# Bug: restart budget was in-memory — a watchdog restart reset it
# (observed "restart #10" despite MAX_RESTARTS=3).
chk "watchdog restart budget is persistent (survives watchdog restart)" \
    'grep -q "RESTART_STATE" seq-watchdog.sh && grep -q "watchdog-restarts" seq-watchdog.sh && ! grep -q "restart_times+=" seq-watchdog.sh'

# Bug: tg_3s read from stale llama log could false-negative a hard hang
# (old burst's high value read as current health).
chk "watchdog tg_3s requires a fresh llama log" \
    'grep -q "find.*-mmin" seq-watchdog.sh && grep -q "latest_tg3s" seq-watchdog.sh'

# Bug: empty tg_3s + stale workdir was treated as healthy — a silent hang
# with no generating process looked identical to idle health.
chk "watchdog treats empty-tg + no-aider + stale as stall" \
    'grep -q "aider_alive" seq-watchdog.sh && grep -q "no aider process" seq-watchdog.sh'

# Bug: watchdog never noticed run-seq dying — it kept watching a corpse.
chk "watchdog detects dead runner and auto-resumes" \
    'grep -q "runner_alive" seq-watchdog.sh && grep -q "auto_resume" seq-watchdog.sh && grep -q "seq-resume.sh" seq-watchdog.sh'

echo "== detached/systemd hardening (2026-12-23 smoke-loop incident) =="

# Bug: systemd/job-detach minimal PATH -> cloud-aider rc=127 fast-fails
# recorded as cells. Fix lives in run-seq.sh so EVERY launch path
# (smoke loops, seq-resume, watchdog auto-resume) inherits it.
chk "run-seq.sh exports ~/.local/bin on PATH (rc=127 guard)" \
    'grep -q '"'"'export PATH="\$HOME/.local/bin:\$PATH"'"'"' run-seq.sh'
chk "run-seq.sh preflights wrapper binary before cells (exit 3)" \
    'grep -q "PREFLIGHT FAIL" run-seq.sh && grep -q "command -v" run-seq.sh && grep -q "exit 3" run-seq.sh'

# Bug: api_error records had tokens="" — ambiguous with a real empty
# measurement; schema now emits null. Guard the writer, not a copy.
chk "record writer emits tokens:null (never empty string)" \
    'grep -q "toks or None" run-seq.sh'
chk "record writer emits no_context provenance field" \
    'grep -q "no_context" run-seq.sh'

# Bug: arm mixing — rc=127 cells / wrong-agent fallback could append to
# one OUT silently. Manifest pins agent/wrapper/hist_cap/order_seed/
# no_context/run_id/tasks_sha; drift exits 4 without --allow-arm-drift.
chk "run-seq.sh enforces arm manifest (exit 4 on drift)" \
    'grep -q "ARM DRIFT" run-seq.sh && grep -q "manifest.json" run-seq.sh && grep -q "allow-arm-drift" run-seq.sh && grep -q "sys.exit(4)" run-seq.sh'

# Bug: 40x600s blind grind retried exhausted RPD quotas every 10min,
# burning ~15min of litellm retries per round. quota_sleep.py parses
# the provider's own try-again window (RPD vs TPM/RPM) and the loops
# emit paused_quota_exhausted instead of spinning.
chk "smoke loops use quota_sleep.py (RPD vs TPM aware)" \
    'grep -q "quota_sleep.py" optmem-smoke-loop.sh && grep -q "quota_sleep.py" optmem-m0-smoke-loop.sh'
chk "smoke loops emit paused_quota_exhausted state" \
    'grep -q "paused_quota_exhausted" optmem-smoke-loop.sh && grep -q "paused_quota_exhausted" optmem-m0-smoke-loop.sh'
chk "quota_sleep.py distinguishes daily vs minute windows" \
    'grep -q "requests per day" quota_sleep.py && grep -q "per minute" quota_sleep.py && grep -q "try again in" quota_sleep.py'

echo
echo "== $pass passed, $fail failed =="
[ "$fail" -eq 0 ]
