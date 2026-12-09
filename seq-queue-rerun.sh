#!/usr/bin/env bash
# seq-queue-rerun.sh — wait for the active seq run to finish, then start a
# clean rerun. Created 2026-12-10 after t02-t10 were contaminated by the
# llama-serve "loading" race (fixed: ensure now waits for ready).
#
# MODE=fresh (default): full clean rerun, new history dir + new OUT.
#   Scientifically correct — t02-t10 need their ORIGINAL early-sequence
#   history context; appending them after t19 would leak later-task turns
#   and scramble the carryover condition this arm measures.
# MODE=filtered: remove t01-t10 records from the current OUT and --resume
#   on the same history dir. Cheaper but confounded — only use if the
#   fresh run is not affordable.
#
# Usage: nohup ./seq-queue-rerun.sh > results/seq-rerun-queue.log 2>&1 &
set -u
cd "$(dirname "$0")"
MODE="${MODE:-fresh}"
CUR_OUT="results/hev-seq-local-013904.jsonl"
LOG="results/seq-rerun-queue.log"

say() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG"; }

# Wait for any run-seq.sh to exit (the current run's parent + per-cell
# children all match; our own pgrep pattern must not match this script).
while pgrep -f 'bash ./run-seq\.sh' >/dev/null 2>&1; do
    say "run-seq still active; waiting 60s"
    sleep 60
done
say "run-seq finished"

# Stop the old watchdog — it watches the old history dir.
pkill -f 'seq-watchdog\.sh' 2>/dev/null || true
sleep 2

if [ "$MODE" = filtered ]; then
    say "MODE=filtered: stripping t01-t10 records from $CUR_OUT"
    python3 - "$CUR_OUT" <<'PY'
import json, sys
p = sys.argv[1]
rows = [json.loads(l) for l in open(p)]
keep = [r for r in rows if not (1 <= r.get("task_index", 99) <= 10
        or r.get("api_error"))]
with open(p, "w") as f:
    for r in keep:
        f.write(json.dumps(r) + "\n")
print(f"kept {len(keep)}/{len(rows)} records")
PY
    HIST="results/seq-work/local-20261208-223309"
    nohup env LOCAL_AGENT_CTX=12288 LOCAL_AGENT_MEM=6G AIDER_TIMEOUT=3600 \
        ./run-seq.sh --agent local --tasks all --resume \
        --out "$CUR_OUT" --history-dir "$HIST" \
        >> "results/seq-local-rerun.log" 2>&1 &
    RUN_PID=$!
    sleep 3
    # newest history dir is still the same one in filtered mode
    nohup env EVAL_CTX=12288 EVAL_MEM=6G \
        ./seq-watchdog.sh "$HIST" "$CUR_OUT" \
        >> "results/seq-watchdog-rerun.log" 2>&1 &
else
    say "MODE=fresh: clean rerun, new history dir"
    OUT="results/hev-seq-local-rerun-$(date +%H%M%S).jsonl"
    nohup env LOCAL_AGENT_CTX=12288 LOCAL_AGENT_MEM=6G AIDER_TIMEOUT=3600 \
        ./run-seq.sh --agent local --tasks all --out "$OUT" \
        >> "results/seq-local-rerun.log" 2>&1 &
    RUN_PID=$!
    sleep 3
    # history dir is created by run-seq as results/seq-work/local-<ts>; wait for it
    for i in $(seq 1 30); do
        HIST=$(ls -td results/seq-work/local-*/ 2>/dev/null | head -1)
        [ -n "$HIST" ] && [ "$HIST" != "results/seq-work/local-20261208-223309/" ] && break
        sleep 2
    done
    HIST=${HIST%/}
    say "watching history dir: $HIST"
    nohup env EVAL_CTX=12288 EVAL_MEM=6G \
        ./seq-watchdog.sh "$HIST" "$OUT" \
        >> "results/seq-watchdog-rerun.log" 2>&1 &
fi

say "rerun launched (run pid $RUN_PID, MODE=$MODE)"
wait "$RUN_PID" 2>/dev/null || true
say "rerun finished"
