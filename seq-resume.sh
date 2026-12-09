#!/usr/bin/env bash
# seq-resume.sh — resume a seq run paused by seq-pause.sh.
#
# Reads results/seq-active.env (written by seq-pause.sh), ensures
# llama-server is up with the SAME ctx/mem it had at pause time, then
# relaunches run-seq.sh --resume --history-dir and seq-watchdog.sh.
# Completed cells are skipped via --resume; the in-flight cell reruns
# with its partial turn preserved in chat-history.md.
#
# Usage: seq-resume.sh [--dry-run]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$ROOT/results/seq-active.env"
DRY=0
for a in "$@"; do case "$a" in --dry-run) DRY=1 ;; *) echo "unknown arg: $a" >&2; exit 2 ;; esac; done

[ -f "$ENV_FILE" ] || { echo "seq-resume: no $ENV_FILE — run seq-pause.sh first (or pass state manually)"; exit 1; }
# shellcheck disable=SC1090
source "$ENV_FILE"
: "${AGENT:=local}" "${CTX:=8192}" "${MEM:=5G}"
[ -n "$OUT" ] && [ -n "$HIST_DIR" ] || { echo "seq-resume: OUT/HIST_DIR missing in $ENV_FILE"; exit 1; }
OUT="$(realpath -m -- "$OUT")"; HIST_DIR="$(realpath -m -- "$HIST_DIR")"

# --- ensure llama-server with the paused config ------------------------------
if curl -sf --max-time 3 http://127.0.0.1:8080/health >/dev/null 2>&1; then
    running_ctx=$(tr '\0' '\n' < "$(pgrep -f 'llama-server.*--port 8080' | head -1)/cmdline" 2>/dev/null | grep -A1 '^-c$' | tail -1)
    if [ "$running_ctx" != "$CTX" ]; then
        echo "seq-resume: server up but ctx=$running_ctx != paused ctx=$CTX — restarting"
        llama-serve stop >/dev/null 2>&1; sleep 3
        llama-serve serve --ctx "$CTX" --mem "$MEM" >/dev/null 2>&1 &
    else
        echo "seq-resume: llama-server already healthy at ctx=$CTX"
    fi
else
    echo "seq-resume: starting llama-server ctx=$CTX mem=$MEM"
    llama-serve serve --ctx "$CTX" --mem "$MEM" >/dev/null 2>&1 &
fi
# wait for health (model load takes ~1-2min under memory pressure)
for i in $(seq 1 36); do
    curl -sf --max-time 2 http://127.0.0.1:8080/health >/dev/null 2>&1 && break
    sleep 5
done
curl -sf --max-time 2 http://127.0.0.1:8080/health >/dev/null 2>&1 \
    || { echo "seq-resume: llama-server failed to become healthy — see: llama-serve logs p8080"; exit 1; }
echo "seq-resume: llama-server healthy"

# --- relaunch run + watchdog --------------------------------------------------
LOG="$ROOT/results/seq-resume-$(date +%Y%m%d-%H%M%S).log"
CMD="env LOCAL_AGENT_CTX=$CTX LOCAL_AGENT_MEM=$MEM AIDER_TIMEOUT=3600 ./run-seq.sh --agent $AGENT --tasks all --out $OUT --resume --history-dir $HIST_DIR"
WDOG="env EVAL_CTX=$CTX EVAL_MEM=$MEM ./seq-watchdog.sh $HIST_DIR $OUT"
echo "seq-resume: $CMD"
echo "seq-resume: $WDOG  (log: results/seq-watchdog-$(basename "$HIST_DIR").log)"
[ "$DRY" -eq 1 ] && { echo "[dry-run] not launching"; exit 0; }

cd "$ROOT"
nohup env LOCAL_AGENT_CTX="$CTX" LOCAL_AGENT_MEM="$MEM" AIDER_TIMEOUT=3600 \
    ./run-seq.sh --agent "$AGENT" --tasks all --out "$OUT" --resume \
    --history-dir "$HIST_DIR" > "$LOG" 2>&1 &
echo "seq-resume: run pid $! (log $LOG)"
nohup env EVAL_CTX="$CTX" EVAL_MEM="$MEM" \
    ./seq-watchdog.sh "$HIST_DIR" "$OUT" \
    > "$ROOT/results/seq-watchdog-$(basename "$HIST_DIR").log" 2>&1 &
echo "seq-resume: watchdog pid $!"
echo "seq-resume: resumed — $DONE_AT_PAUSE cells were already recorded"
