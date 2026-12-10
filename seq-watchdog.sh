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
#   AUTO_RESUME=1       relaunch dead run-seq via seq-resume.sh (needs
#                       results/seq-active.env matching this run's OUT/HIST)
#   RESUME_COOLDOWN_S=600  min seconds between auto-resume attempts
#
# Restart budget is PERSISTED to <results>.watchdog-restarts so a watchdog
# restart cannot reset it (in-memory budget once allowed "restart #10").
#
# Exit: runs until killed or <workdir>/.seq-done appears (run-seq.sh
# touches it on completion). Logs to stdout; safe under nohup.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
WORKDIR="$(realpath -m -- "${1:?usage: seq-watchdog.sh <seq-work-dir> [results.jsonl>}")"
RESULTS="${2:-}"
[ -n "$RESULTS" ] && RESULTS="$(realpath -m -- "$RESULTS")"
STALL_MIN="${STALL_MIN:-25}"
MAX_RESTARTS="${MAX_RESTARTS:-3}"
WATCH_WINDOW_MIN="${WATCH_WINDOW_MIN:-60}"
AUTO_RESUME="${AUTO_RESUME:-1}"
RESUME_COOLDOWN_S="${RESUME_COOLDOWN_S:-600}"
RESTART_STATE="${RESULTS:+${RESULTS%.jsonl}.watchdog-restarts}"
[ -z "$RESTART_STATE" ] && RESTART_STATE="$WORKDIR/.watchdog-restarts"
LAST_AUTO_RESUME_FILE="$WORKDIR/.watchdog-last-resume"
# Restart config: defaults are the eval-safe small footprint; override per
# run when the experiment needs a larger context (e.g. EVAL_CTX=8192
# EVAL_MEM=5G for unbounded persistent sessions — ctx 4096 cannot fit them).
EVAL_CTX="${EVAL_CTX:-4096}"
EVAL_MEM="${EVAL_MEM:-4G}"

# grace from watchdog start too: a server mid-load when the watchdog
# launches must not be restarted (last_restart=0 would defeat the check)
last_restart=$(date +%s)
log() { echo "[watchdog $(date +%H:%M:%S)] $*"; }

# Persistent restart budget: epoch timestamps appended to RESTART_STATE,
# pruned to WATCH_WINDOW_MIN on read. Survives watchdog restarts.
restart_count() {
    local cutoff=$(( $(date +%s) - WATCH_WINDOW_MIN * 60 )) kept=0 t
    local tmp; tmp=$(mktemp)
    if [ -f "$RESTART_STATE" ]; then
        while read -r t; do
            [[ "$t" =~ ^[0-9]+$ && "$t" -gt "$cutoff" ]] && { echo "$t" >> "$tmp"; kept=$((kept+1)); }
        done < "$RESTART_STATE"
    fi
    mv "$tmp" "$RESTART_STATE" 2>/dev/null || true
    echo "$kept"
}
record_restart() { date +%s >> "$RESTART_STATE"; }

# server_state: ok | loading | down
# "Loading model" (503 during model load, ~2min on this box) is a STARTING
# server, not a dead one — restarting it mid-load causes a crash loop.
server_state() {
    local body
    body=$(curl -s --max-time 3 http://127.0.0.1:8080/health 2>/dev/null) || { echo down; return; }
    if echo "$body" | grep -q '"status":"ok"'; then echo ok
    elif echo "$body" | grep -qi 'loading'; then echo loading
    else echo down; fi
}

# newest mtime (epoch) anywhere under the workdir
newest_mtime() {
    find "$WORKDIR" -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -1 | cut -d. -f1
}

# latest tg_3s from llama-server logs — ONLY if the log is fresh.
# print_timing lines stream every ~3s during generation; a stale tg_3s
# value from an old burst must not read as current health (audit:
# stale-high = false negative on hard hangs, stale-low = false positive).
LLAMA_LOG=$(ls -t "$HOME"/.local/share/local-agent/llama-serve/p*.log 2>/dev/null | head -1)
latest_tg3s() {
    [ -n "$LLAMA_LOG" ] || return 0
    # fresh = written within the last 120s (generation emits lines ~3s)
    [ -n "$(find "$LLAMA_LOG" -mmin -2 2>/dev/null)" ] || return 0
    grep -oE 'tg_3s = *[0-9.]+' "$LLAMA_LOG" | tail -1 | grep -oE '[0-9.]+$'
}

# aider process for THIS run's history (empty if none)
aider_alive() {
    pgrep -f "chat-history-file $WORKDIR/chat-history.md" >/dev/null 2>&1
}

# run-seq.sh process for THIS run (matched by history dir basename —
# RUN_ID is unique per run). Empty output = runner dead.
runner_alive() {
    pgrep -f "run-seq.sh.*--history-dir.*$WORKDIR" >/dev/null 2>&1 \
        || pgrep -f "run-seq.sh.*$WORKDIR" >/dev/null 2>&1
}

# dead-runner response: auto-resume via seq-resume.sh when the pause env
# matches this run, else alert. Cooldown prevents resume loops.
auto_resume() {
    [ "$AUTO_RESUME" = "1" ] || { log "runner dead — AUTO_RESUME=0, manual resume needed"; return; }
    local envf="$ROOT/results/seq-active.env"
    [ -f "$envf" ] || { log "runner dead — no seq-active.env, manual resume needed"; return; }
    # env must describe THIS run (same OUT + HIST_DIR), else a stale env
    # from another run would bind the wrong pair (audit: mismatched pairs)
    local eout ehist
    eout=$(grep -E '^OUT=' "$envf" | cut -d= -f2-)
    ehist=$(grep -E '^HIST_DIR=' "$envf" | cut -d= -f2-)
    [ "$eout" = "$RESULTS" ] && [ "$ehist" = "$WORKDIR" ] \
        || { log "runner dead — seq-active.env mismatch (out=$eout hist=$ehist), manual resume needed"; return; }
    local now last=0
    now=$(date +%s); [ -f "$LAST_AUTO_RESUME_FILE" ] && last=$(cat "$LAST_AUTO_RESUME_FILE" 2>/dev/null || echo 0)
    [ $((now - last)) -lt "$RESUME_COOLDOWN_S" ] && return
    echo "$now" > "$LAST_AUTO_RESUME_FILE"
    log "runner dead — auto-resuming via seq-resume.sh (cooldown ${RESUME_COOLDOWN_S}s)"
    ( cd "$ROOT" && nohup ./seq-resume.sh >> results/seq-watchdog-auto-resume.log 2>&1 & )
}

# NOTE: swap_used is deliberately NOT a signal — Linux does not drain swap
# promptly, so used-swap stays high even when the box is healthy again.

restart_llama() {
    log "RESTARTING llama-server (ctx=$EVAL_CTX mem=$EVAL_MEM) — restart #$(restart_count)"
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
    last_restart=$(date +%s)
    log "restart issued; aider will retry automatically"
}

log "watching $WORKDIR (ctx=$EVAL_CTX mem=$EVAL_MEM, stall>${STALL_MIN}m, restart budget $MAX_RESTARTS/${WATCH_WINDOW_MIN}m persistent)"
while true; do
    sleep 300  # check every 5 min
    [ -d "$WORKDIR" ] || { log "workdir gone — exiting"; exit 0; }
    # run finished cleanly — stop watching
    [ -f "$WORKDIR/.seq-done" ] && { log "run complete (.seq-done) — exiting"; exit 0; }

    # dead-runner detection: run-seq gone but run not marked done.
    # Independent of workdir staleness — catches instant crashes too.
    if ! runner_alive; then
        log "run-seq.sh not running and no .seq-done — dead runner"
        auto_resume
        continue
    fi

    newest=$(newest_mtime)
    [ -z "$newest" ] && { log "no files under workdir yet — waiting"; continue; }
    age_min=$(( ($(date +%s) - newest) / 60 ))
    [ "$age_min" -lt "$STALL_MIN" ] && continue

    tg=$(latest_tg3s)
    state=$(server_state)
    thrash=0
    if [ "$state" = "down" ]; then
        thrash=1  # server down/unreachable
    elif [ "$state" = "loading" ]; then
        # post-restart load window: never restart a loading server
        if [ $(( $(date +%s) - last_restart )) -lt 900 ]; then
            log "server loading after recent restart — grace, waiting"
            continue
        fi
        thrash=1  # loading >15min with no recent restart = genuinely stuck
    elif [ -n "$tg" ] && awk -v t="$tg" 'BEGIN{exit !(t+0 < 0.5)}'; then
        thrash=1  # generating but at thrash speed
    elif [ -z "$tg" ] && ! aider_alive; then
        # empty tg + stale workdir + server ok + NO aider process = the
        # runner is alive but nothing is generating — a silent hang,
        # not health. (empty tg alone is NOT proof of health.)
        thrash=1
        log "state=ok but tg empty and no aider process — treating as stall"
    fi

    if [ "$thrash" -eq 0 ]; then
        log "stale ${age_min}m but healthy (state=$state tg_3s=${tg:-idle} aider=$(aider_alive && echo yes || echo no)) — waiting"
        continue
    fi

    nrestarts=$(restart_count)
    if [ "$nrestarts" -ge "$MAX_RESTARTS" ]; then
        log "stall confirmed (age=${age_min}m state=$state tg_3s=${tg:-n/a}) but restart budget exhausted ($nrestarts/$MAX_RESTARTS in ${WATCH_WINDOW_MIN}m, persisted) — manual intervention needed"
        continue
    fi
    log "STALL: workdir idle ${age_min}m, state=$state tg_3s=${tg:-n/a} — restarting llama-server"
    record_restart
    restart_llama
done
