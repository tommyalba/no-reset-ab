#!/usr/bin/env bash
# run-ab.sh — No Reset A/B harness: agent × context-condition × task.
#
# Usage:
#   ./run-ab.sh --agent local|groq --condition minimal|wake|full|prod
#               [--tasks t01-fizzbuzz,t02-fix-add|all] [--out results/run-<ts>.jsonl]
#               [--resume] [--dry-run]
#
# Each cell: fresh copy of fixture input/ -> work/, run aider
# non-interactively, then run the task's check.py grader. One JSONL record
# per cell. --resume skips (agent, condition, task) cells already present in
# --out — it continues a run, it does not retry failures; delete a record to
# rerun that cell. With --resume and no --out, the newest matching
# results/ab-<agent>-<condition>-*.jsonl is used. --dry-run prints the plan
# without touching workspaces.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TASKS_DIR="$ROOT/fixtures/tasks"
AGENT="" CONDITION="" TASKS="all" OUT="" DRY=0 RESUME=0
# Circuit breaker (seq-audit §3): abort after FAILFAST_N consecutive
# EXECUTED cells that never got a real model attempt. Strict predicate —
# pass==0 AND empty tokens AND api_error==false AND wall<=FAILFAST_WALL_S —
# so genuine fast failures and classified API errors never trip it.
consec_no_attempt=0
FAILFAST_N="${FAILFAST_N:-3}"
FAILFAST_WALL_S="${FAILFAST_WALL_S:-120}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agent) AGENT="${2:?--agent needs a value}"; shift 2 ;;
        --condition) CONDITION="${2:?--condition needs a value}"; shift 2 ;;
        --tasks) TASKS="${2:?--tasks needs a value}"; shift 2 ;;
        --out) OUT="${2:?--out needs a value}"; shift 2 ;;
        --resume) RESUME=1; shift ;;
        --dry-run) DRY=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done
[[ "$AGENT" == "local" || "$AGENT" == "groq" ]] || { echo "--agent must be local|groq" >&2; exit 2; }
[[ "$CONDITION" == "minimal" || "$CONDITION" == "wake" || "$CONDITION" == "full" || "$CONDITION" == "prod" ]] \
    || { echo "--condition must be minimal|wake|full|prod" >&2; exit 2; }
[[ "$AGENT" == "local" ]] && WRAP=local-aider || WRAP="cloud-aider --provider groq"

if [[ -z "$OUT" ]]; then
    if [[ $RESUME -eq 1 ]]; then
        OUT=$(ls -t "$ROOT"/results/ab-${AGENT}-${CONDITION}-*.jsonl 2>/dev/null | head -1)
        [[ -n "$OUT" ]] || { echo "--resume: no prior ab-${AGENT}-${CONDITION}-*.jsonl" >&2; exit 2; }
        echo "resume out: $OUT"
    else
        OUT="$ROOT/results/ab-${AGENT}-${CONDITION}-$(date +%Y%m%d-%H%M%S).jsonl"
    fi
fi
[[ $DRY -eq 0 ]] && mkdir -p "$(dirname "$OUT")"
# Run-scoped workspace/log names: concurrent runs share fixtures/tasks/*/
# and must not rm -rf each other's work dirs or logs.
RUN_ID=$(basename "$OUT" .jsonl)

# Provenance: harness + wake-cache + repo state at run start.
CTX_DIR="$HOME/.config/local-agent"
HARNESS=$(sha256sum "$CTX_DIR/agent-context.sh" 2>/dev/null | cut -c1-12)
WAKE=$(sha256sum "$CTX_DIR/.memo-wake-cache.md" 2>/dev/null | cut -c1-12)
REPO=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo "nogit")
[[ -n $(git -C "$ROOT" status --porcelain 2>/dev/null) ]] && REPO="$REPO-dirty"

if [[ "$TASKS" == "all" ]]; then
    TASK_LIST=$(ls "$TASKS_DIR" | grep '^t[0-9]' | sort)
else
    TASK_LIST=$(echo "$TASKS" | tr ',' '\n')
fi

# Fixed-string resume check: order-independent, no regex pitfalls.
already_done() { # $1=task
    [[ $RESUME -eq 1 && -f "$OUT" ]] || return 1
    grep -F "\"task\": \"$1\"" "$OUT" | grep -F "\"agent\": \"$AGENT\"" \
        | grep -qF "\"condition\": \"$CONDITION\""
}

run_cell() {
    local task="$1"
    local tdir="$TASKS_DIR/$task"
    local work="$tdir/work-$RUN_ID"
    local prompt_file="$tdir/prompt.txt"
    local check="$tdir/check.py"
    [[ -d "$tdir/input" ]] || { echo "skip $task: no input/" >&2; return 0; }
    [[ -f "$prompt_file" && -f "$check" ]] || { echo "skip $task: missing prompt.txt/check.py" >&2; return 0; }

    # Files to hand aider: every regular file under input/, repo-relative.
    local files=() f
    while IFS= read -r f; do files+=("${f#./}"); done \
        < <(cd "$tdir/input" && find . -type f ! -path './__pycache__/*' ! -name '*.pyc' | sort)
    ((${#files[@]})) || { echo "skip $task: empty input/" >&2; return 0; }

    # --resume: skip cells already recorded in OUT.
    if already_done "$task"; then
        echo "[resume] skip $AGENT/$CONDITION/$task (already in $OUT)"
        return 0
    fi

    if [[ $DRY -eq 1 ]]; then
        echo "[dry] $AGENT/$CONDITION/$task -> $WRAP --message <prompt> ${files[*]} (in $work)"
        return 0
    fi

    rm -rf "$work"; mkdir -p "$work"
    cp -r "$tdir/input/." "$work/"
    # Isolate the workspace as its own git repo: aider resolves file args
    # against the repo root, so without this it edits fixture input/ files.
    git -C "$work" init -q
    git -C "$work" config user.email ab@local && git -C "$work" config user.name ab

    local prompt; prompt=$(cat "$prompt_file")
    local start end rc pass log tok apierr check_tail crc check_out wall_s
    start=$(date +%s)

    log="$tdir/agent-${AGENT}-${CONDITION}-$RUN_ID.log"
    ( cd "$work" && \
      if [[ "$CONDITION" == "minimal" ]]; then
          AGENT_NO_CONTEXT=1 $WRAP --message "$prompt" --yes "${files[@]}" \
              </dev/null >"$log" 2>&1
      elif [[ "$CONDITION" == "wake" ]]; then
          AGENT_WAKE_ONLY=1 $WRAP --message "$prompt" --yes "${files[@]}" \
              </dev/null >"$log" 2>&1
      elif [[ "$CONDITION" == "prod" ]]; then
          $WRAP --message "$prompt" --yes "${files[@]}" \
              </dev/null >"$log" 2>&1
      else
          AGENT_FULL_CONTEXT=1 $WRAP --message "$prompt" --yes "${files[@]}" \
              </dev/null >"$log" 2>&1
      fi )
    rc=$?
    end=$(date +%s)
    wall_s=$((end-start))

    check_out=$(python3 "$check" "$work" 2>&1); crc=$?
    check_tail=$(printf '%s\n' "$check_out" | tail -3 | tr '\n' ' ' | cut -c1-200)
    [[ $crc -eq 0 ]] && pass=1 || pass=0
    # "Tokens:" trailer: sent may be '<1k' or '6.5k', received is a raw count.
    tok=$(grep -oE "Tokens: [0-9.]+k? sent, [0-9.]+k? received" "$log" | tail -1 | sed 's/Tokens: //')
    # api_error only when the run errored AND never completed a request —
    # transient RateLimitError retries that succeed still print "Tokens:".
    # error_kind splits the conflated bucket: rate_limit (quota/TPM),
    # ctx_overflow (request too large), server, conn_or_badreq.
    apierr=false; errkind=none
    if grep -qiE "RateLimitError|BadRequestError|Request too large|InternalServerError|APIConnectionError|APITimeoutError|Connection refused|ServiceUnavailable|Service Unavailable" "$log" \
       && ! grep -qE "Tokens: .* received" "$log"; then
        apierr=true
        if   grep -qiE "RateLimitError" "$log"; then errkind=rate_limit
        elif grep -qiE "Request too large" "$log"; then errkind=ctx_overflow
        elif grep -qiE "InternalServerError|ServiceUnavailable|Service Unavailable" "$log"; then errkind=server
        elif grep -qiE "APITimeoutError" "$log"; then errkind=timeout
        else errkind=conn_or_badreq; fi
    fi

    TS="$(date -Is)" RC=$rc PASS=$pass WALL=$wall_s TOK="$tok" APIERR="$apierr" ERRKIND="$errkind" \
    CHECK="$check_tail" AGENT="$AGENT" COND="$CONDITION" TASK="$task" OUT="$OUT" \
    HARNESS="$HARNESS" WAKE="$WAKE" REPO="$REPO" \
    python3 - <<'PY'
import json, os
rec = {"ts": os.environ["TS"], "agent": os.environ["AGENT"],
       "condition": os.environ["COND"], "task": os.environ["TASK"],
       "rc": int(os.environ["RC"]), "pass": int(os.environ["PASS"]),
       "wall_s": int(os.environ["WALL"]),
       "tokens": os.environ["TOK"], "api_error": os.environ["APIERR"] == "true",
       "error_kind": os.environ.get("ERRKIND", "none"),
       "check_tail": os.environ["CHECK"],
       "harness": os.environ["HARNESS"], "wake": os.environ["WAKE"],
       "repo": os.environ["REPO"]}
open(os.environ["OUT"], "a").write(json.dumps(rec) + "\n")
print(json.dumps(rec))
PY

    # Circuit breaker check (executed cells only — resume skips return early).
    if [[ "$pass" -eq 0 && "$apierr" == "false" && -z "$tok" && "$wall_s" -le "$FAILFAST_WALL_S" ]]; then
        consec_no_attempt=$((consec_no_attempt+1))
    else
        consec_no_attempt=0
    fi
    if [[ "$consec_no_attempt" -ge "$FAILFAST_N" ]]; then
        echo "CIRCUIT BREAKER: $consec_no_attempt consecutive no-attempt cells (last=$task wall=${wall_s}s tok=empty api_error=false pass=0)" >&2
        exit 10
    fi
}

while IFS= read -r t; do
    [[ -n "$t" ]] && run_cell "$t"
done <<< "$TASK_LIST"
echo "done -> $OUT"
