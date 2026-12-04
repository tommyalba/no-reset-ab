#!/usr/bin/env bash
# run-seq.sh — No Reset replication: N tasks in ONE persistent aider session
# (shared --chat-history-file + --restore-chat-history) vs fresh-per-task.
#
# The fresh-per-task baseline already exists: results/ab-{local,groq}-wake-*.jsonl
# (wake-only injection, new default). This script only runs the persistent arm.
#
# Usage:
#   ./run-seq.sh --agent local|groq [--tasks t01-fizzbuzz,...|all]
#                [--out results/seq-*.jsonl] [--resume] [--dry-run]
#
# --resume: reuse the newest seq-work/<agent>-* dir that actually contains a
# chat-history.md, and skip tasks already recorded in --out (with no --out,
# the newest results/seq-<agent>-*.jsonl is used). The in-flight task that
# crashed is rerun; its partial turn stays in the shared history.
# position = index in the full sorted task list, stable across resumes and
# subsets. Resume continues a run; it does not retry failures — delete a
# record to rerun that cell.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TASKS_DIR="$ROOT/fixtures/tasks"
AGENT="" TASKS="all" OUT="" DRY=0 RESUME=0
SEQ_ROOT="$ROOT/results/seq-work"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agent) AGENT="${2:?--agent needs a value}"; shift 2 ;;
        --tasks) TASKS="${2:?--tasks needs a value}"; shift 2 ;;
        --out) OUT="${2:?--out needs a value}"; shift 2 ;;
        --resume) RESUME=1; shift ;;
        --dry-run) DRY=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done
[[ "$AGENT" == "local" || "$AGENT" == "groq" ]] || { echo "--agent must be local|groq" >&2; exit 2; }
[[ "$AGENT" == "local" ]] && WRAP=local-aider || WRAP="cloud-aider --provider groq"

if [[ -z "$OUT" ]]; then
    if [[ $RESUME -eq 1 ]]; then
        OUT=$(ls -t "$ROOT"/results/seq-${AGENT}-*.jsonl 2>/dev/null | head -1)
        [[ -n "$OUT" ]] || { echo "--resume: no prior seq-${AGENT}-*.jsonl" >&2; exit 2; }
        echo "resume out: $OUT"
    else
        OUT="$ROOT/results/seq-${AGENT}-persistent-$(date +%Y%m%d-%H%M%S).jsonl"
    fi
fi
mkdir -p "$(dirname "$OUT")"

# Provenance: harness + wake-cache + repo state at run start.
CTX_DIR="$HOME/.config/local-agent"
HARNESS=$(sha256sum "$CTX_DIR/agent-context.sh" 2>/dev/null | cut -c1-12)
WAKE=$(sha256sum "$CTX_DIR/.memo-wake-cache.md" 2>/dev/null | cut -c1-12)
REPO=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo "nogit")
[[ -n $(git -C "$ROOT" status --porcelain 2>/dev/null) ]] && REPO="$REPO-dirty"

ALL_TASKS=$(ls "$TASKS_DIR" | grep '^t[0-9]' | sort)
if [[ "$TASKS" == "all" ]]; then
    TASK_LIST="$ALL_TASKS"
else
    TASK_LIST=$(echo "$TASKS" | tr ',' ' ')
fi

# History dir: --resume scans newest->oldest for a dir that actually has a
# chat-history.md (empty dirs from dry-runs/aborts are skipped); otherwise a
# fresh timestamped dir.
if [[ $RESUME -eq 1 ]]; then
    HIST_DIR=""
    while IFS= read -r d; do
        [[ -f "$d/chat-history.md" ]] && { HIST_DIR="$d"; break; }
    done < <(ls -dt "$SEQ_ROOT/$AGENT"-* 2>/dev/null)
    [[ -n "$HIST_DIR" ]] || { echo "--resume: no chat-history.md under $SEQ_ROOT/$AGENT-*" >&2; exit 2; }
else
    HIST_DIR="$SEQ_ROOT/$AGENT-$(date +%Y%m%d-%H%M%S)"
fi
mkdir -p "$HIST_DIR"
HIST_FILE="$HIST_DIR/chat-history.md"
echo "history: $HIST_FILE"

for t in $TASK_LIST; do
    # position = index in the full sorted task list (stable across subsets/resume)
    POS=$(printf '%s\n' "$ALL_TASKS" | grep -nx "$t" | cut -d: -f1)
    [[ -n "$POS" ]] || { echo "skip unknown task $t" >&2; continue; }
    tdir="$TASKS_DIR/$t"
    work="$tdir/work-seq"
    prompt_file="$tdir/prompt.txt"
    check="$tdir/check.py"
    [[ -f "$prompt_file" && -f "$check" ]] || { echo "skip $t: missing prompt.txt/check.py" >&2; continue; }
    mapfile -t inputs < <(find "$tdir/input" -maxdepth 1 -type f | sort)
    ((${#inputs[@]})) || { echo "skip $t: empty input/" >&2; continue; }

    # --resume: skip cells already recorded in OUT.
    if [[ $RESUME -eq 1 && -f "$OUT" ]] && \
       grep -q "\"agent\": \"$AGENT\".*\"condition\": \"persistent\".*\"task\": \"$t\"" "$OUT"; then
        echo "[resume] skip $AGENT/persistent/$t pos=$POS (already in $OUT)"
        continue
    fi

    rm -rf "$work"; mkdir -p "$work"
    cp -r "$tdir/input/." "$work/"
    git -C "$work" init -q
    git -C "$work" config user.email ab@local && git -C "$work" config user.name ab

    local_files=()
    for f in "${inputs[@]}"; do local_files+=("$(basename "$f")"); done
    prompt=$(cat "$prompt_file")
    start=$(date +%s)

    if [[ $DRY -eq 1 ]]; then
        echo "[dry] $AGENT/persistent/$t pos=$POS hist=$HIST_FILE files=${local_files[*]}"
        continue
    fi

    # Persistent session: shared chat history accumulates across tasks.
    # Wake-only injection pinned explicitly (was the agent-context.sh default;
    # pinning keeps the arm stable if the default ever flips again).
    log="$tdir/agent-${AGENT}-seq.log"
    ( cd "$work" && \
      AGENT_WAKE_ONLY=1 $WRAP --message "$prompt" --yes "${local_files[@]}" \
          --chat-history-file "$HIST_FILE" --restore-chat-history \
          >"$log" 2>&1 )
    rc=$?
    end=$(date +%s)

    local crc check_out
    check_out=$(python3 "$check" "$work" 2>&1); crc=$?
    check_tail=$(printf '%s\n' "$check_out" | tail -3 | tr '\n' ' ' | cut -c1-200)
    [[ $crc -eq 0 ]] && pass=1 || pass=0
    # "Tokens:" trailer: sent may be '<1k' or '6.5k', received is a raw count.
    tok=$(grep -oE "Tokens: [0-9.]+k? sent, [0-9.]+k? received" "$log" | tail -1 | sed 's/Tokens: //')
    # api_error only when the run errored AND never completed a request —
    # transient RateLimitError retries that succeed still print "Tokens:".
    if grep -qiE "RateLimitError|BadRequestError|Request too large|InternalServerError|APIConnectionError" "$log" \
       && ! grep -qE "Tokens: .* received" "$log"; then apierr=true; else apierr=false; fi

    TS="$(date -Is)" RC=$rc PASS=$pass WALL=$((end-start)) TOK="$tok" APIERR="$apierr" \
    CHECK="$check_tail" AGENT="$AGENT" TASK="$t" POS=$POS OUT="$OUT" \
    HARNESS="$HARNESS" WAKE="$WAKE" REPO="$REPO" \
    python3 - <<'PY'
import json, os
rec = {"ts": os.environ["TS"], "agent": os.environ["AGENT"],
       "condition": "persistent", "task": os.environ["TASK"],
       "position": int(os.environ["POS"]),
       "rc": int(os.environ["RC"]), "pass": int(os.environ["PASS"]),
       "wall_s": int(os.environ["WALL"]),
       "tokens": os.environ["TOK"], "api_error": os.environ["APIERR"] == "true",
       "check_tail": os.environ["CHECK"],
       "harness": os.environ["HARNESS"], "wake": os.environ["WAKE"],
       "repo": os.environ["REPO"]}
open(os.environ["OUT"], "a").write(json.dumps(rec) + "\n")
print(json.dumps(rec))
PY
done
echo "done -> $OUT (history: $HIST_FILE)"
