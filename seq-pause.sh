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
[ -n "$OUT" ] && [ -n "$HIST_DIR" ] || { echo "seq-pause: could not parse --out/--history-dir from pid $RUN_PID"; exit 1; }
OUT="$(realpath -m -- "$OUT")"; HIST_DIR="$(realpath -m -- "$HIST_DIR")"

# --- capture server config actually in use ---------------------------------
LLAMA_PID=$(pgrep -f 'llama-server.*--port 8080' | head -1)
CTX=8192; MEM=5G
if [ -n "$LLAMA_PID" ]; then
    c=$(tr '\0' '\n' < "/proc/$LLAMA_PID/cmdline" | grep -A1 '^-c$' | tail -1)
    [ -n "$c" ] && CTX="$c"
    bytes=$(systemctl --user show llama-serve-p8080 -p MemoryMax --value 2>/dev/null)
    [ -n "$bytes" ] && [ "$bytes" != "infinity" ] && MEM="$((bytes/1024/1024/1024))G"
fi

# --- record state -----------------------------------------------------------
DONE=$(wc -l < "$OUT" 2>/dev/null || echo 0)
cat > "$ENV_FILE" <<EOF
# Written by seq-pause.sh $(date -Is) — consumed by seq-resume.sh
AGENT=$AGENT
OUT=$OUT
HIST_DIR=$HIST_DIR
CTX=$CTX
MEM=$MEM
DONE_AT_PAUSE=$DONE
EOF
echo "seq-pause: recorded $ENV_FILE (agent=$AGENT cells_done=$DONE ctx=$CTX mem=$MEM)"

# --- stop watchdog first (it would restart the server we're about to stop) --
if [ "$KEEP_WATCHDOG" -eq 0 ]; then
    pkill -f 'seq-watchdog\.sh' 2>/dev/null && echo "seq-pause: watchdog stopped" || true
fi

# --- kill run-seq.sh parents BEFORE aider, so the loop can't spawn next cell
pkill -f "run-seq\.sh.*$(basename "$OUT")" 2>/dev/null || true
pkill -f "run-seq\.sh" 2>/dev/null || true
sleep 1
# aider cmdline carries the history path — match on it to avoid hitting
# aider processes belonging to other runs.
HIST_BASE=$(basename "$HIST_DIR")
pkill -f "chat-history-file .*$HIST_BASE" 2>/dev/null || true
pkill -f 'bin/aider' 2>/dev/null || true
sleep 2

# --- optionally stop llama-server (frees ~3.5GB RSS for other sessions) ----
if [ "$KEEP_SERVER" -eq 0 ]; then
    llama-serve stop >/dev/null 2>&1 && echo "seq-pause: llama-server stopped" || true
else
    echo "seq-pause: llama-server left running (--keep-server)"
fi

LEFT=$(pgrep -f 'run-seq\.sh|bin/aider' | wc -l)
echo "seq-pause: done — $DONE cells recorded; resume with: seq-resume.sh"
[ "$LEFT" -eq 0 ] || echo "seq-pause: WARNING $LEFT run process(es) still alive — check manually"
