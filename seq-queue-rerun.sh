#!/usr/bin/env bash
# seq-queue-rerun.sh — wait for the active seq run to finish, then start a
# clean rerun. Created 2026-12-10 after t02-t10 were contaminated by the
# llama-serve "loading" race (fixed: ensure now waits for ready).
#
# Always MODE=fresh: full clean rerun, new history dir + new OUT.
#   Scientifically correct — contaminated early cells need their ORIGINAL
#   early-sequence history context; reusing a later history leaks
#   later-task turns and scrambles the carryover condition this arm
#   measures. The old MODE=filtered path was removed 2026-12-11: it also
#   deleted api_error records that are legitimate measurements (quota /
#   ctx-overflow ceilings), violating the rerun policy in AGENTS.md.
#
# Usage: nohup ./seq-queue-rerun.sh > results/seq-rerun-queue.log 2>&1 &
set -u
cd "$(dirname "$0")"
LOG="results/seq-rerun-queue.log"

say() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG"; }

# Wait for any run-seq.sh to exit (the current run's parent + per-cell
# children all match; our own pgrep pattern must not match this script).
while pgrep -f 'bash ./run-seq\.sh' >/dev/null 2>&1; do
    say "run-seq still active; waiting 60s"
    sleep 60
done
say "run-seq finished"

# Stop the old watchdog — it watches the old history dir. Scoped to the
# watchdogs' own args; a bare pkill would hit unrelated runs.
for wpid in $(pgrep -f 'seq-watchdog\.sh' 2>/dev/null); do kill "$wpid" 2>/dev/null || true; done
sleep 2

say "MODE=fresh: clean rerun, new history dir"
PREV_HIST=$(ls -td results/seq-work/local-*/ 2>/dev/null | head -1)
OUT="results/hev-seq-local-rerun-$(date +%H%M%S).jsonl"
nohup env LOCAL_AGENT_CTX=12288 LOCAL_AGENT_MEM=6G AIDER_TIMEOUT=3600 \
    ./run-seq.sh --agent local --tasks all --out "$OUT" \
    >> "results/seq-local-rerun.log" 2>&1 &
RUN_PID=$!
sleep 3
# history dir is created by run-seq as results/seq-work/local-<ts>; wait for
# a dir NEWER than the pre-launch newest (avoids binding the old history).
HIST=""
for i in $(seq 1 30); do
    NEWEST=$(ls -td results/seq-work/local-*/ 2>/dev/null | head -1)
    if [ -n "$NEWEST" ] && [ "$NEWEST" != "$PREV_HIST" ]; then HIST="$NEWEST"; break; fi
    sleep 2
done
HIST=${HIST:-$NEWEST}
HIST=${HIST%/}
say "watching history dir: $HIST"
nohup env EVAL_CTX=12288 EVAL_MEM=6G \
    ./seq-watchdog.sh "$HIST" "$OUT" \
    >> "results/seq-watchdog-rerun.log" 2>&1 &

say "rerun launched (run pid $RUN_PID, MODE=fresh)"
wait "$RUN_PID" 2>/dev/null || true
say "rerun finished"
