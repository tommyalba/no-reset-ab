#!/usr/bin/env bash
# run-seq.sh — No Reset replication: N tasks in ONE persistent aider session
# (shared --chat-history-file + --restore-chat-history) vs fresh-per-task.
#
# The fresh-per-task baseline already exists: results/ab-{local,groq}-wake-*.jsonl
# (wake-only injection, new default). This script only runs the persistent arm.
#
# Usage:
#   ./run-seq.sh --agent local|groq [--tasks t01,t02|all] [--out results/seq-*.jsonl]
#                [--resume] [--dry-run]
#
# --resume: reuse the newest existing $SEQ_ROOT/$AGENT-* chat history and skip
# tasks already recorded in --out. The in-flight task that crashed (no record)
# is rerun; its partial turn stays in the shared history, as in a real resume.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TASKS_DIR="$ROOT/fixtures/tasks"
AGENT="" TASKS="all" OUT="" DRY=0 RESUME=0
SEQ_ROOT="$ROOT/results/seq-work"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agent) AGENT="$2"; shift 2 ;;
        --tasks) TASKS="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        --resume) RESUME=1; shift ;;
        --dry-run) DRY=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done
[[ "$AGENT" == "local" || "$AGENT" == "groq" ]] || { echo "--agent must be local|groq" >&2; exit 2; }
[[ "$AGENT" == "local" ]] && WRAP=local-aider || WRAP="cloud-aider --provider groq"
OUT="${OUT:-$ROOT/results/seq-${AGENT}-persistent-$(date +%Y%m%d-%H%M%S).jsonl}"

# Provenance: harness + repo state at run start (records survive context drift).
HARNESS=$(sha256sum "$HOME/.config/local-agent/agent-context.sh" 2>/dev/null | cut -c1-12)
REPO=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo "nogit")

if [[ "$TASKS" == "all" ]]; then
    TASK_LIST=$(ls "$TASKS_DIR" | grep '^t[0-9]' | sort)
else
    TASK_LIST=$(echo "$TASKS" | tr ',' ' ')
fi

# History dir: --resume reuses the newest existing one so the persistent
# session's accumulated context is preserved; otherwise a fresh timestamped dir.
if [[ $RESUME -eq 1 ]]; then
    HIST_DIR=$(ls -dt "$SEQ_ROOT/$AGENT"-* 2>/dev/null | head -1)
    [[ -n "$HIST_DIR" && -f "$HIST_DIR/chat-history.md" ]] \
        || { echo "--resume: no chat-history.md under $SEQ_ROOT/$AGENT-*" >&2; exit 2; }
else
    HIST_DIR="$SEQ_ROOT/$AGENT-$(date +%Y%m%d-%H%M%S)"
fi
mkdir -p "$HIST_DIR" "$(dirname "$OUT")"
HIST_FILE="$HIST_DIR/chat-history.md"
echo "history: $HIST_FILE"

POS=0
for t in $TASK_LIST; do
    POS=$((POS+1))
    tdir="$TASKS_DIR/$t"
    [[ -d "$tdir" ]] || { echo "skip unknown task $t" >&2; continue; }
    work="$tdir/work-seq"
    prompt_file="$tdir/prompt.txt"
    check="$tdir/check.py"
    target_file=$(find "$tdir/input" -maxdepth 1 -name '*.py' | sort | head -1)
    [[ -n "$target_file" ]] || { echo "skip $t: no .py in input/" >&2; continue; }
    target_file=$(basename "$target_file")

    # --resume: skip cells already recorded in OUT.
    if [[ $RESUME -eq 1 && -f "$OUT" ]] && \
       grep -q "\"agent\": \"$AGENT\".*\"condition\": \"persistent\".*\"task\": \"$t\"" "$OUT"; then
        echo "[resume] skip $AGENT/persistent/$t pos=$POS (already in $OUT)"
        continue
    fi

    rm -rf "$work"; mkdir -p "$work"
    cp "$tdir/input/$target_file" "$work/"
    git -C "$work" init -q
    git -C "$work" config user.email ab@local && git -C "$work" config user.name ab

    prompt=$(cat "$prompt_file")
    start=$(date +%s)

    if [[ $DRY -eq 1 ]]; then
        echo "[dry] $AGENT/persistent/$t pos=$POS hist=$HIST_FILE"
        continue
    fi

    # Persistent session: shared chat history accumulates across tasks.
    # Wake-only context is now the agent-context.sh default.
    log="$tdir/agent-${AGENT}-seq.log"
    ( cd "$work" && \
      $WRAP --message "$prompt" --yes "$target_file" \
          --chat-history-file "$HIST_FILE" --restore-chat-history \
          >"$log" 2>&1 )
    rc=$?
    end=$(date +%s)

    if python3 "$check" "$work" >/dev/null 2>&1; then pass=1; else pass=0; fi
    tok=$(grep -oE "Tokens: [0-9.]+k sent, [0-9.]+k received" "$log" | tail -1 | sed 's/Tokens: //')
    if grep -qiE "RateLimitError|BadRequestError|Request too large|InternalServerError|APIConnectionError" "$log"; then apierr=true; else apierr=false; fi

    TS="$(date -Is)" RC=$rc PASS=$pass WALL=$((end-start)) TOK="$tok" APIERR="$apierr" \
    AGENT="$AGENT" TASK="$t" POS=$POS OUT="$OUT" HARNESS="$HARNESS" REPO="$REPO" \
    python3 - <<'PY'
import json, os
rec = {"ts": os.environ["TS"], "agent": os.environ["AGENT"],
       "condition": "persistent", "task": os.environ["TASK"],
       "position": int(os.environ["POS"]),
       "rc": int(os.environ["RC"]), "pass": int(os.environ["PASS"]),
       "wall_s": int(os.environ["WALL"]),
       "tokens": os.environ["TOK"], "api_error": os.environ["APIERR"] == "true",
       "harness": os.environ["HARNESS"], "repo": os.environ["REPO"]}
open(os.environ["OUT"], "a").write(json.dumps(rec) + "\n")
print(json.dumps(rec))
PY
done
echo "done -> $OUT (history: $HIST_FILE)"
