#!/usr/bin/env bash
# seq-pause.sh — pause the active harness-eval seq run, resumable later.
#
# Kills run-seq.sh + aider + seq-watchdog + llama-server (frees ~4GB RAM
# for other sessions), and records run state to results/seq-active.env
# so `seq-resume.sh` can pick up exactly where things stopped.
#
# Safe to run mid-cell: the in-flight cell reruns on resume; its partial
# turn stays in chat-history.md. Completed cells are protected by --resume.
#
# Usage: seq-pause.sh [--keep-server] [--keep-watchdog]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SEQ_ROOT="$ROOT/results/seq-work"
ENV_FILE="$ROOT/results/seq-active.env"
KEEP_SERVER=0 KEEP_WATCHDOG=0
for a in "$@"; do
    case "$a" in
        --keep-server)   KEEP_SERVER=1 ;;
        --keep-watchdog) KEEP_WATCHDOG=1 ;;
        *) echo "unknown arg: $a" >&2; exit 2 ;;
    esac
done

# --- locate the active run -------------------------------------------------
# Match only the real script process (`bash ./run-seq.sh ...`) — a wrapper
# `bash -c` launcher also has run-seq.sh in its cmdline but no --out arg.
RUN_PID=""
for pid in $(pgrep -f 'bash \./run-seq\.sh' 2>/dev/null); do
    cmd=$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null)
    [[ "$cmd" == *"--out"* ]] && { RUN_PID=$pid; break; }
done
[ -n "$RUN_PID" ] || { echo "seq-pause: no active run-seq.sh found"; exit 1; }

CMD=$(tr '\0' '\n' < "/proc/$RUN_PID/cmdline")
arg_after() { awk -v k="$1" 'prev==k{print; exit} {prev=$0}' <<< "$CMD"; }
AGENT="$(arg_after --agent)"; AGENT="${AGENT:-local}"
OUT="$(arg_after --out)";   OUT="${OUT:-}"
HIST_DIR="$(arg_after --history-dir)"
TASKS="$(arg_after --tasks)";          TASKS="${TASKS:-all}"
HIST_CAP="$(arg_after --hist-cap)"     # empty = unbounded arm
ORDER_SEED="$(arg_after --order-seed)" # empty = sorted order
NOCTX=0; [[ "$CMD" == *"--no-context"* ]] && NOCTX=1
[ -n "$OUT" ] && [ -n "$HIST_DIR" ] || { echo "seq-pause: could not parse --out/--history-dir from pid $RUN_PID"; exit 1; }
OUT="$(realpath -m -- "$OUT")"; HIST_DIR="$(realpath -m -- "$HIST_DIR")"

# --- capture launch env + server config actually in use ---------------------
# The run's own environ is authoritative for LOCAL_AGENT_* (audit: falling
# back to defaults when the server is down recorded a wrong ctx/mem pair).
RUN_ENV=$(tr '\0' '\n' < "/proc/$RUN_PID/environ" 2>/dev/null || true)
renv() { grep "^$1=" <<< "$RUN_ENV" | head -1 | cut -d= -f2-; }
CTX="$(renv LOCAL_AGENT_CTX)"; MEM="$(renv LOCAL_AGENT_MEM)"
MODEL="$(renv LOCAL_AGENT_MODEL)"
# Fallbacks: server cmdline -c, then systemd MemoryMax, then fleet defaults.
LLAMA_PID=$(pgrep -f 'llama-server.*--port 8080' | head -1)
if [ -z "$CTX" ] && [ -n "$LLAMA_PID" ]; then
    CTX=$(tr '\0' '\n' < "/proc/$LLAMA_PID/cmdline" | grep -A1 '^-c$' | tail -1)
fi
if [ -z "$MEM" ] && [ -n "$LLAMA_PID" ]; then
    bytes=$(systemctl --user show llama-serve-p8080 -p MemoryMax --value 2>/dev/null)
    [ -n "$bytes" ] && [ "$bytes" != "infinity" ] && MEM="$((bytes/1024/1024/1024))G"
fi
CTX="${CTX:-8192}"; MEM="${MEM:-5G}"

# --- record state -----------------------------------------------------------
# Arm flags MUST round-trip: resuming a --hist-cap/--order-seed/--no-context
# run without them silently changes the experimental condition (audit 4.1).
DONE=$(wc -l < "$OUT" 2>/dev/null || echo 0)
RESUME_COUNT=0
[ -f "$ENV_FILE" ] && RESUME_COUNT=$(grep -c '^RESUME_COUNT=' "$ENV_FILE" 2>/dev/null || echo 0)
cat > "$ENV_FILE" <<EOF
# Written by seq-pause.sh $(date -Is) — consumed by seq-resume.sh
AGENT=$AGENT
OUT=$OUT
HIST_DIR=$HIST_DIR
TASKS=$TASKS
HIST_CAP=$HIST_CAP
ORDER_SEED=$ORDER_SEED
NOCTX=$NOCTX
MODEL=$MODEL
CTX=$CTX
MEM=$MEM
DONE_AT_PAUSE=$DONE
RESUME_COUNT=$((RESUME_COUNT+1))
EOF
echo "seq-pause: recorded $ENV_FILE (agent=$AGENT cells_done=$DONE ctx=$CTX mem=$MEM tasks=$TASKS hist_cap=${HIST_CAP:-none} seed=${ORDER_SEED:-none} noctx=$NOCTX)"

# --- stop watchdog first, scoped to THIS run's history dir -------------------
# A bare pkill would kill watchdogs belonging to other concurrent runs.
HIST_BASE=$(basename "$HIST_DIR")
if [ "$KEEP_WATCHDOG" -eq 0 ]; then
    for wpid in $(pgrep -f "seq-watchdog\.sh.*$HIST_BASE" 2>/dev/null); do
        kill "$wpid" 2>/dev/null && echo "seq-pause: watchdog $wpid stopped" || true
    done
fi

# --- kill this run's processes only (scoped by --out / history path) ---------
# run-seq.sh parents first so the loop can't spawn the next cell; then the
# aider children, which all carry --chat-history-file .../<HIST_BASE>/.
pkill -f "run-seq\.sh.*$(basename "$OUT")" 2>/dev/null || true
sleep 1
pkill -f "chat-history-file .*/$HIST_BASE/" 2>/dev/null || true
pkill -f "chat-history-file .*$HIST_BASE" 2>/dev/null || true
sleep 2

# --- optionally stop llama-server (frees ~3.5GB RSS for other sessions) ----
if [ "$KEEP_SERVER" -eq 0 ]; then
    llama-serve stop >/dev/null 2>&1 && echo "seq-pause: llama-server stopped" || true
else
    echo "seq-pause: llama-server left running (--keep-server)"
fi

LEFT=$(pgrep -f "run-seq\.sh.*$(basename "$OUT")|chat-history-file .*$HIST_BASE" | wc -l)
echo "seq-pause: done — $DONE cells recorded; resume with: seq-resume.sh"
[ "$LEFT" -eq 0 ] || echo "seq-pause: WARNING $LEFT run process(es) still alive — check manually"
