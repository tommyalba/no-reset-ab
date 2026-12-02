#!/usr/bin/env bash
# run-ab.sh — No Reset A/B harness: agent × context-condition × task.
#
# Usage:
#   ./run-ab.sh --agent local|groq --condition minimal|full [--tasks t01,t02|all]
#               [--out results/run-<ts>.jsonl] [--dry-run]
#
# Each cell: fresh copy of fixture input -> work/, run aider non-interactively,
# then run the task's check.py grader. One JSONL record per cell.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TASKS_DIR="$ROOT/fixtures/tasks"
AGENT="" CONDITION="" TASKS="all" OUT="" DRY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agent) AGENT="$2"; shift 2 ;;
        --condition) CONDITION="$2"; shift 2 ;;
        --tasks) TASKS="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        --dry-run) DRY=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done
[[ -z "$AGENT" || -z "$CONDITION" ]] && { echo "need --agent and --condition" >&2; exit 2; }
[[ "$AGENT" == "local" ]] && WRAP=local-aider || WRAP="cloud-aider --provider groq"
OUT="${OUT:-$ROOT/results/ab-${AGENT}-${CONDITION}-$(date +%Y%m%d-%H%M%S).jsonl}"
mkdir -p "$(dirname "$OUT")"

if [[ "$TASKS" == "all" ]]; then
    TASK_LIST=$(ls "$TASKS_DIR" | grep '^t[0-9]')
else
    TASK_LIST=$(echo "$TASKS" | tr ',' ' ')
fi

run_cell() {
    local task="$1"
    local tdir="$TASKS_DIR/$task"
    local work="$tdir/work"
    local prompt_file="$tdir/prompt.txt"
    local check="$tdir/check.py"
    local target_file
    target_file=$(find "$tdir/input" -maxdepth 1 -name '*.py' | head -1)
    target_file=$(basename "$target_file")

    rm -rf "$work"; mkdir -p "$work"
    cp "$tdir/input/$target_file" "$work/"
    # Isolate the workspace as its own git repo: aider resolves file args
    # against the repo root, so without this it edits fixture input/ files.
    git -C "$work" init -q
    git -C "$work" config user.email ab@local && git -C "$work" config user.name ab

    local prompt; prompt=$(cat "$prompt_file")
    local start end rc pass
    start=$(date +%s)

    if [[ $DRY -eq 1 ]]; then
        echo "[dry] $AGENT/$CONDITION/$task -> $WRAP --message <prompt> $target_file (in $work)"
        return 0
    fi

    ( cd "$work" && \
      if [[ "$CONDITION" == "minimal" ]]; then
          AGENT_NO_CONTEXT=1 $WRAP --message "$prompt" --yes "$target_file" \
              >"$tdir/agent-${AGENT}-${CONDITION}.log" 2>&1
      elif [[ "$CONDITION" == "wake" ]]; then
          AGENT_WAKE_ONLY=1 $WRAP --message "$prompt" --yes "$target_file" \
              >"$tdir/agent-${AGENT}-${CONDITION}.log" 2>&1
      else
          $WRAP --message "$prompt" --yes "$target_file" \
              >"$tdir/agent-${AGENT}-${CONDITION}.log" 2>&1
      fi )
    rc=$?
    end=$(date +%s)

    if python3 "$check" "$work" >/dev/null 2>&1; then pass=1; else pass=0; fi

    python3 - "$OUT" <<PY
import json, sys
rec = {
  "ts": "$(date -Is)", "agent": "$AGENT", "condition": "$CONDITION",
  "task": "$task", "rc": $rc, "pass": $pass,
  "wall_s": $((end-start)),
}
open(sys.argv[1], "a").write(json.dumps(rec) + "\n")
print(json.dumps(rec))
PY
}

for t in $TASK_LIST; do
    [[ -d "$TASKS_DIR/$t" ]] || { echo "skip unknown task $t" >&2; continue; }
    run_cell "$t"
done
echo "done -> $OUT"
