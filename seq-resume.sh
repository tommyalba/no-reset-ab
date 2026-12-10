#!/usr/bin/env bash
# seq-resume.sh — resume a seq run paused by seq-pause.sh.
#
# Reads results/seq-active.env (written by seq-pause.sh), ensures
# llama-server is up with the SAME ctx/mem/model it had at pause time,
# then relaunches run-seq.sh --resume --history-dir and seq-watchdog.sh
# WITH the original arm flags (--tasks/--hist-cap/--order-seed/--no-context)
# — dropping them silently changes the experimental condition.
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
: "${AGENT:=local}" "${CTX:=8192}" "${MEM:=5G}" "${TASKS:=all}" "${NOCTX:=0}"
[ -n "$OUT" ] && [ -n "$HIST_DIR" ] || { echo "seq-resume: OUT/HIST_DIR missing in $ENV_FILE"; exit 1; }
OUT="$(realpath -m -- "$OUT")"; HIST_DIR="$(realpath -m -- "$HIST_DIR")"
[ -f "$OUT" ] || { echo "seq-resume: OUT not found: $OUT"; exit 1; }
[ -f "$HIST_DIR/chat-history.md" ] || echo "seq-resume: WARNING no chat-history.md in $HIST_DIR (run may have died before first cell)" >&2

# --- duplicate-run guard -----------------------------------------------------
# Two run-seq.sh processes on the same OUT interleave records and corrupt
# the shared chat history. Refuse if a matching run is already alive.
OUT_BASE=$(basename "$OUT")
for pid in $(pgrep -f 'bash \./run-seq\.sh' 2>/dev/null); do
    pcmd=$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null)
    pout=$(awk 'prev=="--out"{print; exit} {prev=$0}' <<< "$pcmd")
    [ "$(basename "${pout:-none}")" = "$OUT_BASE" ] && {
        echo "seq-resume: run-seq.sh already active (pid $pid) for $OUT_BASE — refusing duplicate"; exit 1; }
done

# --- arm flags ---------------------------------------------------------------
EXTRA_ARGS=()
[ "$TASKS" != "all" ] && EXTRA_ARGS+=(--tasks "$TASKS")
[ -n "${HIST_CAP:-}" ] && EXTRA_ARGS+=(--hist-cap "$HIST_CAP")
[ -n "${ORDER_SEED:-}" ] && EXTRA_ARGS+=(--order-seed "$ORDER_SEED")
[ "${NOCTX:-0}" = "1" ] && EXTRA_ARGS+=(--no-context)
MODEL_ARG=(); [ -n "${MODEL:-}" ] && MODEL_ARG=(LOCAL_AGENT_MODEL="$MODEL")

# --- ensure llama-server with the paused config ------------------------------
# Tri-state probe: 503 "Loading model" means a load is IN PROGRESS — wait,
# never restart (the curl -sf bug this replaces killed in-flight loads).
# --dry-run is READ-ONLY here: probe and print the plan, never stop/ensure.
server_state() {
    local body
    body=$(curl -s --max-time 3 http://127.0.0.1:8080/health 2>/dev/null) || { echo down; return; }
    if echo "$body" | grep -q '"status":"ok"'; then echo ok
    elif echo "$body" | grep -qi 'loading'; then echo loading
    else echo down; fi
}
running_ctx() {
    local p; p=$(pgrep -f 'llama-server.*--port 8080' | head -1)
    [ -n "$p" ] && tr '\0' '\n' < "/proc/$p/cmdline" 2>/dev/null | grep -A1 '^-c$' | tail -1
}
SRV_STATE=$(server_state); RC_CTX=$(running_ctx)
NEED_SERVER_ACTION=0
case "$SRV_STATE" in
    ok)
        if [ -n "$RC_CTX" ] && [ "$RC_CTX" != "$CTX" ]; then
            echo "seq-resume: server up but ctx=$RC_CTX != paused ctx=$CTX — would restart at ctx=$CTX"
            NEED_SERVER_ACTION=1
        else
            echo "seq-resume: llama-server already healthy at ctx=${RC_CTX:-$CTX}"
        fi ;;
    loading) echo "seq-resume: server still loading — would wait for ready (not restart)"; NEED_SERVER_ACTION=1 ;;
    *)       echo "seq-resume: server down — would start llama-server ctx=$CTX mem=$MEM"; NEED_SERVER_ACTION=1 ;;
esac
if [ "$DRY" -eq 1 ]; then
    echo "[dry-run] server action needed=$NEED_SERVER_ACTION — server untouched"
elif [ "$NEED_SERVER_ACTION" = 1 ]; then
    [ "$SRV_STATE" = "ok" ] && { llama-serve stop >/dev/null 2>&1; sleep 3; }
    llama-serve ensure --ctx "$CTX" --mem "$MEM" -- \
        --jinja --chat-template-kwargs '{"enable_thinking":false}' || exit 1
    echo "seq-resume: llama-server healthy"
else
    echo "seq-resume: llama-server healthy"
fi

# --- relaunch run + watchdog --------------------------------------------------
LOG="$ROOT/results/seq-resume-$(date +%Y%m%d-%H%M%S).log"
echo "seq-resume: env LOCAL_AGENT_CTX=$CTX LOCAL_AGENT_MEM=$MEM AIDER_TIMEOUT=3600 ./run-seq.sh --agent $AGENT --tasks ${TASKS} --out $OUT --resume --history-dir $HIST_DIR ${EXTRA_ARGS[*]:-}"
echo "seq-resume: env EVAL_CTX=$CTX EVAL_MEM=$MEM ./seq-watchdog.sh $HIST_DIR $OUT"
[ "$DRY" -eq 1 ] && { echo "[dry-run] not launching"; exit 0; }

cd "$ROOT"
nohup env LOCAL_AGENT_CTX="$CTX" LOCAL_AGENT_MEM="$MEM" AIDER_TIMEOUT=3600 \
    ${MODEL_ARG[@]+"${MODEL_ARG[@]}"} \
    ./run-seq.sh --agent "$AGENT" --tasks "$TASKS" --out "$OUT" --resume \
    --history-dir "$HIST_DIR" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} > "$LOG" 2>&1 &
echo "seq-resume: run pid $! (log $LOG)"
nohup env EVAL_CTX="$CTX" EVAL_MEM="$MEM" \
    ./seq-watchdog.sh "$HIST_DIR" "$OUT" \
    > "$ROOT/results/seq-watchdog-$(basename "$HIST_DIR").log" 2>&1 &
echo "seq-resume: watchdog pid $!"
echo "seq-resume: resumed — ${DONE_AT_PAUSE:-?} cells were already recorded (resume #${RESUME_COUNT:-?})"
