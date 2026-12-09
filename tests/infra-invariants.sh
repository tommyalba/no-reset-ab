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

# Bug: __pycache__/.pyc in fixture input dirs got passed to aider.
chk "no stray pycache in fixture input dirs" \
    '! find fixtures/tasks -path "*/input/*" \( -name "__pycache__" -o -name "*.pyc" \) | grep -q .'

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

echo
echo "== $pass passed, $fail failed =="
[ "$fail" -eq 0 ]
