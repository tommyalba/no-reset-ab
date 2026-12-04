#!/usr/bin/env bash
# run-ab.sh — No Reset A/B harness: agent × context-condition × task.
#
# Usage:
#   ./run-ab.sh --agent local|groq --condition minimal|wake|full
#               [--tasks t01,t02|all] [--out results/run-<ts>.jsonl]
#               [--resume] [--dry-run]
#
# Each cell: fresh copy of fixture input -> work/, run aider non-interactively,
# then run the task's check.py grader. One JSONL record per cell.
# --resume skips (agent, condition, task) cells already present in --out.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TASKS_DIR="$ROOT/fixtures/tasks"
AGENT="" CONDITION="" TASKS="all" OUT="" DRY=0 RESUME=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agent) AGENT="$2"; shift 2 ;;
        --condition) CONDITION="$2"; shift 2 ;;
        --tasks) TASKS="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        --resume) RESUME=1; shift ;;
        --dry-run) DRY=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done
[[ "$AGENT" == "local" || "$AGENT" == "groq" ]] || { echo "--agent must be local|groq" >&2; exit 2; }
[[ "$CONDITION" == "minimal" || "$CONDITION" == "wake" || "$CONDITION" == "full" ]] \
    || { echo "--condition must be minimal|wake|full" >&2; exit 2; }
[[ "$AGENT" == "local" ]] && WRAP=local-aider || WRAP="cloud-aider --provider groq"
OUT="${OUT:-$ROOT/results/ab-${AGENT}-${CONDITION}-$(date +%Y%m%d-%H%M%S).jsonl}"
mkdir -p "$(dirname "$OUT")"

# Provenance: harness + repo state at run start (records survive context drift).
HARNESS=$(sha256sum "$HOME/.config/local-agent/agent-context.sh" 2>/dev/null | cut -c1-12)
REPO=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo "nogit")

if [[ "$TASKS" == "all" ]]; then
    TASK_LIST=$(ls "$TASKS_DIR" | grep '^t[0-9]' | sort)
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
    target_file=$(find "$tdir/input" -maxdepth 1 -name '*.py' | sort | head -1)
    [[ -n "$target_file" ]] || { echo "skip $task: no .py in input/" >&2; return 0; }
    target_file=$(basename "$target_file")

    # --resume: skip cells already recorded in OUT.
    if [[ $RESUME -eq 1 && -f "$OUT" ]] && \
       grep -q "\"agent\": \"$AGENT\".*\"condition\": \"$CONDITION\".*\"task\": \"$task\"" "$OUT"; then
        echo "[resume] skip $AGENT/$CONDITION/$task (already in $OUT)"
        return 0
    fi

    rm -rf "$work"; mkdir -p "$work"
    cp "$tdir/input/$target_file" "$work/"
    # Isolate the workspace as its own git repo: aider resolves file args
    # against the repo root, so without this it edits fixture input/ files.
    git -C "$work" init -q
    git -C "$work" config user.email ab@local && git -C "$work" config user.name ab

    local prompt; prompt=$(cat "$prompt_file")
    local start end rc pass log tok apierr
    start=$(date +%s)

    if [[ $DRY -eq 1 ]]; then
        echo "[dry] $AGENT/$CONDITION/$task -> $WRAP --message <prompt> $target_file (in $work)"
        return 0
    fi

    log="$tdir/agent-${AGENT}-${CONDITION}.log"
    ( cd "$work" && \
      if [[ "$CONDITION" == "minimal" ]]; then
          AGENT_NO_CONTEXT=1 $WRAP --message "$prompt" --yes "$target_file" \
              >"$log" 2>&1
      elif [[ "$CONDITION" == "wake" ]]; then
          AGENT_WAKE_ONLY=1 $WRAP --message "$prompt" --yes "$target_file" \
              >"$log" 2>&1
      else
          AGENT_FULL_CONTEXT=1 $WRAP --message "$prompt" --yes "$target_file" \
              >"$log" 2>&1
      fi )
    rc=$?
    end=$(date +%s)

    if python3 "$check" "$work" >/dev/null 2>&1; then pass=1; else pass=0; fi
    tok=$(grep -oE "Tokens: [0-9.]+k sent, [0-9.]+k received" "$log" | tail -1 | sed 's/Tokens: //')
    if grep -qiE "RateLimitError|BadRequestError|Request too large|InternalServerError|APIConnectionError" "$log"; then apierr=true; else apierr=false; fi

    TS="$(date -Is)" RC=$rc PASS=$pass WALL=$((end-start)) TOK="$tok" APIERR="$apierr" \
    AGENT="$AGENT" COND="$CONDITION" TASK="$task" OUT="$OUT" HARNESS="$HARNESS" REPO="$REPO" \
    python3 - <<'PY'
import json, os
rec = {"ts": os.environ["TS"], "agent": os.environ["AGENT"],
       "condition": os.environ["COND"], "task": os.environ["TASK"],
       "rc": int(os.environ["RC"]), "pass": int(os.environ["PASS"]),
       "wall_s": int(os.environ["WALL"]),
       "tokens": os.environ["TOK"], "api_error": os.environ["APIERR"] == "true",
       "harness": os.environ["HARNESS"], "repo": os.environ["REPO"]}
open(os.environ["OUT"], "a").write(json.dumps(rec) + "\n")
print(json.dumps(rec))
PY
}

for t in $TASK_LIST; do
    [[ -d "$TASKS_DIR/$t" ]] || { echo "skip unknown task $t" >&2; continue; }
    run_cell "$t"
done
echo "done -> $OUT"
