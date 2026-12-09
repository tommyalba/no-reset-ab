#!/usr/bin/env bash
# seq-watchdog.sh — detect and remediate stalled harness-eval seq runs.
#
# Why this exists: a seq run stalled for 4h on swap thrash while monitors
# only reported "still running". This watchdog turns observation into
# action: when the run's workdir goes stale AND llama-server shows
# thrash signatures, it restarts the server with the eval-safe config
# (ctx 4096, mem 4G — the config that completed seq-local-sum4096 in 3.4h).
# aider/litellm auto-retries through the restart; --resume protects cells.
#
# Usage:
#   seq-watchdog.sh <seq-work-dir> [results.jsonl]
#     seq-work-dir  e.g. results/seq-work/local-20261208-223309
#     results.jsonl optional; used only to skip cells already recorded
#
# Env:
#   STALL_MIN=25        minutes without workdir mtime change before checking health
#   MAX_RESTARTS=3      llama-server restarts per WATCH_WINDOW_MIN window
#   WATCH_WINDOW_MIN=60 restart budget window
#
# Exit: runs until killed. Logs to stdout; safe to run under nohup.
set -uo pipefail

WORKDIR="${1:?usage: seq-watchdog.sh <seq-work-dir> [results.jsonl>}"
RESULTS="${2:-}"
STALL_MIN="${STALL_MIN:-25}"
MAX_RESTARTS="${MAX_RESTARTS:-3}"
WATCH_WINDOW_MIN="${WATCH_WINDOW_MIN:-60}"
# Restart config: defaults are the eval-safe small footprint; override per
# run when the experiment needs a larger context (e.g. EVAL_CTX=8192
# EVAL_MEM=5G for unbounded persistent sessions — ctx 4096 cannot fit them).
EVAL_CTX="${EVAL_CTX:-4096}"
EVAL_MEM="${EVAL_MEM:-4G}"

restart_times=()
log() { echo "[watchdog $(date +%H:%M:%S)] $*"; }

# newest mtime (epoch) anywhere under the workdir
newest_mtime() {
    find "$WORKDIR" -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -1 | cut -d. -f1
}

# latest tg_3s from llama-server logs (empty if none)
latest_tg3s() {
    llama-serve logs 2>/dev/null | grep -oE 'tg_3s = *[0-9.]+' | tail -1 | grep -oE '[0-9.]+$'
}

# NOTE: swap_used is deliberately NOT a signal — Linux does not drain swap
# promptly, so used-swap stays high even when the box is healthy again.

restart_llama() {
    local now; now=$(date +%s)
    restart_times+=("$now")
    log "RESTARTING llama-server (ctx=$EVAL_CTX mem=$EVAL_MEM) — restart #${#restart_times}"
    llama-serve stop >/dev/null 2>&1 || true
    # wait for port to free (up to 120s — a thrashing server stops slowly)
    for _ in $(seq 1 24); do
        sleep 5
        curl -sf --max-time 2 http://127.0.0.1:8080/health >/dev/null 2>&1 || break
    done
    LOCAL_AGENT_MEM="$EVAL_MEM" LOCAL_AGENT_CTX="$EVAL_CTX" \
        llama-serve ensure --port 8080 --mem "$EVAL_MEM" --ctx "$EVAL_CTX" -- \
        --jinja --chat-template-kwargs '{"enable_thinking":false}' \
        >/dev/null 2>&1 &
    log "restart issued; aider will retry automatically"
}

log "watching $WORKDIR (ctx=$EVAL_CTX mem=$EVAL_MEM, stall>${STALL_MIN}m, restart budget $MAX_RESTARTS/${WATCH_WINDOW_MIN}m)"
while true; do
    sleep 300  # check every 5 min
    [ -d "$WORKDIR" ] || { log "workdir gone — exiting"; exit 0; }

    newest=$(newest_mtime)
    [ -z "$newest" ] && { log "no files under workdir yet — waiting"; continue; }
    age_min=$(( ($(date +%s) - newest) / 60 ))
    [ "$age_min" -lt "$STALL_MIN" ] && continue

    tg=$(latest_tg3s)
    thrash=0
    if ! curl -sf --max-time 3 http://127.0.0.1:8080/health >/dev/null 2>&1; then
        thrash=1  # server down/unhealthy
    elif [ -n "$tg" ] && awk -v t="$tg" 'BEGIN{exit !(t+0 < 0.5)}'; then
        thrash=1  # generating but at thrash speed
    fi

    if [ "$thrash" -eq 0 ]; then
        log "stale ${age_min}m but healthy (tg_3s=${tg:-idle}, server up) — long generation, waiting"
        continue
    fi

    # prune restart budget
    cutoff=$(( $(date +%s) - WATCH_WINDOW_MIN * 60 ))
    restart_times=($(for t in "${restart_times[@]}"; do [ "$t" -gt "$cutoff" ] && echo "$t"; done))
    if [ "${#restart_times[@]}" -ge "$MAX_RESTARTS" ]; then
        log "stall confirmed (age=${age_min}m tg_3s=${tg:-n/a} swap=${swap}MB) but restart budget exhausted — manual intervention needed"
        continue
    fi
    log "STALL: workdir idle ${age_min}m, tg_3s=${tg:-n/a} — restarting llama-server"
    restart_llama
done
