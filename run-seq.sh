#!/usr/bin/env bash
# run-seq.sh — No Reset replication: N tasks in ONE persistent aider session
# (shared --chat-history-file + --restore-chat-history) vs fresh-per-task.
#
# The fresh-per-task baseline already exists: results/ab-{local,groq}-wake-*.jsonl
# (wake-only injection, new default). This script only runs the persistent arm.
#
# Usage:
#   ./run-seq.sh --agent local|groq [--tasks t01-fizzbuzz,...|all]
#                [--out results/seq-*.jsonl] [--history-dir DIR]
#                [--hist-cap N] [--order-seed N] [--no-context]
#                [--resume] [--dry-run]
#
# --hist-cap N: pass --max-chat-history-tokens N to aider (summarization arm).
# --order-seed N: deterministic shuffle of the task list (counterbalancing);
#   position = slot in the executed sequence, task_index = sorted-list index.
#
# --resume: reuse a chat history and skip tasks already recorded in --out.
# History dir resolution order: --history-dir > newest seq-work/<agent>-*
# dir containing chat-history.md (empty dirs skipped). With --resume and no
# --out, the newest results/seq-<agent>-*.jsonl is used. The in-flight task
# that crashed is rerun; its partial turn stays in the shared history.
# position = index in the full sorted task list, stable across resumes and
# subsets. Resume continues a run; it does not retry failures — delete a
# record to rerun that cell. --dry-run prints the plan without touching
# workspaces or creating history dirs.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
# systemd user services / job-detach get a minimal PATH — the agent
# wrappers live in ~/.local/bin (rc=127 fast-fails, 2026-12-23). Every
# launch path (smoke loops, seq-resume, watchdog auto-resume) funnels
# through this script, so the fix lives here once.
export PATH="$HOME/.local/bin:$PATH"
# MEMORY_DIR crosses a cd boundary: the per-cell subshell launches aider
# from each task's work-* dir, so a relative path resolves against the
# wrong cwd — memo wake dies "No memory at ...", agent_refresh_wake
# truncates the shared wake cache, and context arms silently lose their
# memory store (voided the entire first powered M0/M1 run, 2026-12-29).
# Resolve once here, in the caller's cwd, before any cd can happen.
if [[ -n "${MEMORY_DIR:-}" && "$MEMORY_DIR" != /* ]]; then
    echo "run-seq: WARNING: relative MEMORY_DIR '$MEMORY_DIR' — resolving to '$PWD/$MEMORY_DIR'" >&2
    MEMORY_DIR="$PWD/$MEMORY_DIR"
    export MEMORY_DIR
fi
TASKS_DIR="$ROOT/fixtures/tasks"
AGENT="" TASKS="all" OUT="" DRY=0 RESUME=0 HIST_DIR="" HIST_CAP="" ORDER_SEED="" NOCTX=0 ALLOW_DRIFT=0
SEQ_ROOT="$ROOT/results/seq-work"
# Circuit breaker (same strict predicate as run-ab.sh): abort after
# FAILFAST_N consecutive no-attempt cells — pass==0 AND empty tokens AND
# api_error==false AND wall<=FAILFAST_WALL_S. Executed cells only.
consec_no_attempt=0
FAILFAST_N="${FAILFAST_N:-3}"
FAILFAST_WALL_S="${FAILFAST_WALL_S:-120}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agent) AGENT="${2:?--agent needs a value}"; shift 2 ;;
        --tasks) TASKS="${2:?--tasks needs a value}"; shift 2 ;;
        --out) OUT="${2:?--out needs a value}"; shift 2 ;;
        --history-dir) HIST_DIR="${2:?--history-dir needs a value}"; shift 2 ;;
        --hist-cap) HIST_CAP="${2:?--hist-cap needs a value}"; shift 2 ;;
        --order-seed) ORDER_SEED="${2:?--order-seed needs a value}"; shift 2 ;;
        --no-context) NOCTX=1; shift ;;
        --resume) RESUME=1; shift ;;
        --dry-run) DRY=1; shift ;;
        --allow-arm-drift) ALLOW_DRIFT=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done
[[ "$AGENT" == "local" || "$AGENT" == "groq" ]] || { echo "--agent must be local|groq" >&2; exit 2; }
[[ "$AGENT" == "local" ]] && WRAP=local-aider || WRAP="cloud-aider --provider groq"

# Preflight (2026-12-23): fail loudly BEFORE any cell when the wrapper
# binary is missing — under systemd/job-detach a stripped PATH produced
# rc=127 "No such file or directory" cells that looked like fast-fails.
WRAP_BIN="${WRAP%% *}"
if ! command -v "$WRAP_BIN" >/dev/null 2>&1; then
    echo "PREFLIGHT FAIL: '$WRAP_BIN' not on PATH (agent=$AGENT)" >&2
    echo "  PATH=$PATH" >&2
    echo "  detached launches need: export PATH=\"\$HOME/.local/bin:\$PATH\"" >&2
    exit 3
fi
if [[ "$AGENT" == "local" ]] && ! command -v llama-serve >/dev/null 2>&1; then
    echo "PREFLIGHT FAIL: 'llama-serve' not on PATH (agent=local)" >&2
    exit 3
fi

if [[ -z "$OUT" ]]; then
    if [[ $RESUME -eq 1 ]]; then
        OUT=$(ls -t "$ROOT"/results/seq-${AGENT}-*.jsonl 2>/dev/null | head -1)
        [[ -n "$OUT" ]] || { echo "--resume: no prior seq-${AGENT}-*.jsonl" >&2; exit 2; }
        echo "resume out: $OUT"
    else
        OUT="$ROOT/results/seq-${AGENT}-persistent-$(date +%Y%m%d-%H%M%S).jsonl"
    fi
fi
[[ $DRY -eq 0 ]] && mkdir -p "$(dirname "$OUT")"

# Provenance: harness + wake-cache + repo state at run start.
CTX_DIR="$HOME/.config/local-agent"
HARNESS=$(sha256sum "$CTX_DIR/agent-context.sh" 2>/dev/null | cut -c1-12)
WAKE=$(sha256sum "$CTX_DIR/.memo-wake-cache.md" 2>/dev/null | cut -c1-12)
REPO=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo "nogit")
[[ -n $(git -C "$ROOT" status --porcelain 2>/dev/null) ]] && REPO="$REPO-dirty"

# Task discovery: t* = original suite; m* = optmem-arm memory suite.
# --tasks all stays t-only so prior runs remain comparable; m-tasks are
# opt-in via explicit --tasks. ALL_TASKS = t-suite then m-suite so
# task_index keeps t-indices frozen (m would sort first alphabetically
# and shift every prior record's index).
T_TASKS=$(ls "$TASKS_DIR" | grep '^t[0-9]' | sort)
M_TASKS=$(ls "$TASKS_DIR" | grep '^m[0-9]' | sort)
ALL_TASKS=$(printf '%s\n%s\n' "$T_TASKS" "$M_TASKS" | sed '/^$/d')
if [[ "$TASKS" == "all" ]]; then
    TASK_LIST="$T_TASKS"
else
    TASK_LIST=$(echo "$TASKS" | tr ',' '\n')
fi

# Counterbalanced order: deterministic shuffle per seed.
if [[ -n "$ORDER_SEED" ]]; then
    TASK_LIST=$(printf '%s\n' "$TASK_LIST" | shuf --random-source=<(yes "$ORDER_SEED" | tr -d '\n'))
fi

# Arm identity for the manifest guard: hash the task SET (order is
# already pinned by order_seed), so a subset/superset run on the same
# OUT is drift, not a silent append.
TASKS_SHA=$(printf '%s\n' "$TASK_LIST" | sort | sha256sum | cut -c1-16)

# History dir: explicit --history-dir wins; --resume scans newest->oldest for
# a dir that actually has chat-history.md; otherwise a fresh timestamped dir.
if [[ -z "$HIST_DIR" ]]; then
    if [[ $RESUME -eq 1 ]]; then
        while IFS= read -r d; do
            [[ -f "$d/chat-history.md" ]] && { HIST_DIR="$d"; break; }
        done < <(ls -dt "$SEQ_ROOT/$AGENT"-* 2>/dev/null)
        [[ -n "$HIST_DIR" ]] || { echo "--resume: no chat-history.md under $SEQ_ROOT/$AGENT-*" >&2; exit 2; }
    else
        HIST_DIR="$SEQ_ROOT/$AGENT-$(date +%Y%m%d-%H%M%S)"
    fi
fi
# Canonicalize: aider runs inside work/ subshells, so a relative
# --history-dir would resolve inside the ephemeral workspace and be wiped.
HIST_DIR="$(realpath -m -- "$HIST_DIR")"
HIST_FILE="$HIST_DIR/chat-history.md"
# Run-scoped workspace/log names: concurrent runs (agents, seeds) share
# fixtures/tasks/*/ and must not rm -rf each other's work dirs or logs.
RUN_ID=$(basename "$HIST_DIR")
echo "history: $HIST_FILE"
# Completion marker for seq-watchdog: cleared at run start, touched at end.
# Watchdog exits when present; dead-runner auto-resume keys off its absence.
[[ $DRY -eq 0 ]] && { mkdir -p "$HIST_DIR"; rm -f "$HIST_DIR/.seq-done"; }

# Write seq-active.env at startup: seq-pause.sh only writes it on pause,
# so a directly-launched run that dies (WSL reboot, OOM, kill) left the
# watchdog's auto-resume with a stale/missing env and it refused to fire
# (trajectory-2, 2026-12-11). Every real run now registers itself.
if [[ $DRY -eq 0 ]]; then
    # Effective ctx/mem: launch env wins, then running server cmdline,
    # then the same defaults seq-pause uses (empty values would make
    # seq-resume fall back to ITS defaults — possibly the wrong pair).
    LLAMA_PID=$(pgrep -f 'llama-server.*--port 8080' | head -1)
    SRV_CTX=""; SRV_MEM=""
    if [[ -n "$LLAMA_PID" ]]; then
        SRV_CTX=$(tr '\0' '\n' < "/proc/$LLAMA_PID/cmdline" 2>/dev/null | grep -A1 '^-c$' | tail -1)
    fi
    if [[ -z "${LOCAL_AGENT_MEM:-}" && -z "$SRV_MEM" ]]; then
        bytes=$(systemctl --user show llama-serve-p8080 -p MemoryMax --value 2>/dev/null)
        [[ -n "$bytes" && "$bytes" != "infinity" ]] && SRV_MEM="$((bytes/1024/1024/1024))G"
    fi
    EFF_CTX="${LOCAL_AGENT_CTX:-${SRV_CTX:-8192}}"
    EFF_MEM="${LOCAL_AGENT_MEM:-${SRV_MEM:-5G}}"
    EFF_MODEL="${LOCAL_AGENT_MODEL:-}"
    DONE_SO_FAR=0; [[ -f "$OUT" ]] && DONE_SO_FAR=$(wc -l < "$OUT" 2>/dev/null || echo 0)
    RESUME_COUNT=0
    [[ -f "$ROOT/results/seq-active.env" ]] && \
        RESUME_COUNT=$(grep '^RESUME_COUNT=' "$ROOT/results/seq-active.env" 2>/dev/null | tail -1 | cut -d= -f2)
    cat > "$ROOT/results/seq-active.env" <<EOF
# Written by run-seq.sh $(date -Is) at launch — consumed by seq-resume.sh / seq-watchdog auto-resume
AGENT=$AGENT
OUT=$OUT
HIST_DIR=$HIST_DIR
TASKS=$TASKS
HIST_CAP=$HIST_CAP
ORDER_SEED=$ORDER_SEED
NOCTX=$NOCTX
MODEL=$EFF_MODEL
CTX=$EFF_CTX
MEM=$EFF_MEM
DONE_AT_PAUSE=$DONE_SO_FAR
RESUME_COUNT=${RESUME_COUNT:-0}
EOF
fi

# --resume skip-set: tasks with at least one VALID recorded attempt for
# this agent+condition. Infra-invalid records (api_error, or the
# no-attempt fast-fail signature) do NOT skip — they must be re-measured.
# This is the P1b fix (2026-12-11): previously the grep matched
# task+agent+condition only, so invalid cells were skipped forever.
SKIP_TASKS=""
if [[ $RESUME -eq 1 && -f "$OUT" ]]; then
    SKIP_TASKS=$(AGENT="$AGENT" OUT="$OUT" python3 - <<'PY'
import json, os
valid = set()
for line in open(os.environ["OUT"]):
    try:
        r = json.loads(line)
    except Exception:
        continue
    if r.get("agent") != os.environ["AGENT"] or r.get("condition") != "persistent":
        continue
    t = r.get("task")
    if not t:
        continue
    # infra_valid is the authoritative classification (covers api_error,
    # fast-fail AND context_ok=false). Records predating the field fall
    # back to the inline derivation.
    iv = r.get("infra_valid")
    if iv is not None:
        if iv:
            valid.add(t)
        continue
    apierr = bool(r.get("api_error"))
    toks = r.get("tokens") or ""
    wall = r.get("wall_s")
    # wall missing on a pass=0/no-token record = hand-written or truncated
    # record; treat as non-attempt (re-measure) rather than valid.
    fastfail = (r.get("pass") == 0 and not toks and not apierr
                and (wall is None or wall <= 120))
    if not (apierr or fastfail):
        valid.add(t)
print(" ".join(sorted(valid)))
PY
)
fi

# Arm-drift manifest (2026-12-23): one OUT file = one experiment arm.
# The M0 smoke loop's rc=127 cells and a hypothetical local-aider
# fallback writing into a groq OUT are both silent-mixing failure
# modes; infra_valid filters bad RECORDS, this guard pins the CONFIG.
# Manifest lives next to OUT as <out>.manifest.json. Compared fields:
# agent, wrapper, hist_cap, order_seed, no_context, run_id, tasks_sha.
# runner_rev is recorded for audit but NOT compared — a runner edit
# mid-run must not stall an unattended loop; record-level infra_valid
# already separates pre/post-fix cells.
MANIFEST="$OUT.manifest.json"
if [[ -f "$MANIFEST" ]]; then
    AGENT="$AGENT" WRAP="$WRAP" HIST_CAP="$HIST_CAP" ORDER_SEED="$ORDER_SEED" \
    NOCTX="$NOCTX" RUN_ID="$RUN_ID" TASKS_SHA="$TASKS_SHA" \
    ALLOW_DRIFT="$ALLOW_DRIFT" MANIFEST="$MANIFEST" OUT="$OUT" \
    python3 - <<'PY'
import hashlib, json, os, sys
m = json.load(open(os.environ["MANIFEST"]))
cur = {"agent": os.environ["AGENT"], "wrapper": os.environ["WRAP"],
       "hist_cap": os.environ["HIST_CAP"] or None,
       "order_seed": os.environ["ORDER_SEED"] or None,
       "no_context": os.environ["NOCTX"] == "1",
       "run_id": os.environ["RUN_ID"], "tasks_sha": os.environ["TASKS_SHA"]}
ch = hashlib.sha256(json.dumps(cur, sort_keys=True).encode()).hexdigest()[:16]
if m.get("config_hash") == ch:
    sys.exit(0)
diffs = {k: (m.get(k), cur[k]) for k in cur if m.get(k) != cur[k]}
print("ARM DRIFT: %s manifest=%s current=%s" % (
    os.environ["OUT"], m.get("config_hash"), ch), file=sys.stderr)
for k, (old, new) in sorted(diffs.items()):
    print("  %s: manifest=%r current=%r" % (k, old, new), file=sys.stderr)
if os.environ["ALLOW_DRIFT"] != "1":
    print("refusing to mix arms on one OUT; pass --allow-arm-drift to override",
          file=sys.stderr)
    sys.exit(4)
print("arm drift allowed via --allow-arm-drift", file=sys.stderr)
PY
    mrc=$?
    [[ $mrc -ne 0 ]] && exit $mrc
elif [[ $DRY -eq 0 ]]; then
    AGENT="$AGENT" WRAP="$WRAP" HIST_CAP="$HIST_CAP" ORDER_SEED="$ORDER_SEED" \
    NOCTX="$NOCTX" RUN_ID="$RUN_ID" TASKS_SHA="$TASKS_SHA" \
    MANIFEST="$MANIFEST" OUT="$OUT" REPO="$REPO" \
    python3 - <<'PY'
import hashlib, json, os, time
cur = {"agent": os.environ["AGENT"], "wrapper": os.environ["WRAP"],
       "hist_cap": os.environ["HIST_CAP"] or None,
       "order_seed": os.environ["ORDER_SEED"] or None,
       "no_context": os.environ["NOCTX"] == "1",
       "run_id": os.environ["RUN_ID"], "tasks_sha": os.environ["TASKS_SHA"]}
ch = hashlib.sha256(json.dumps(cur, sort_keys=True).encode()).hexdigest()[:16]
man = dict(cur)
man.update({"config_hash": ch, "out": os.environ["OUT"],
            "created": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "runner_rev": os.environ.get("REPO", "")})
tmp = os.environ["MANIFEST"] + ".tmp"
with open(tmp, "w") as f:
    json.dump(man, f, indent=2, sort_keys=True)
    f.write("\n")
os.replace(tmp, os.environ["MANIFEST"])
print("manifest: %s config_hash=%s" % (os.environ["MANIFEST"], ch))
PY
fi

while IFS= read -r t; do
    [[ -n "$t" ]] || continue
    # position = slot in the executed sequence (stable for a given order);
    # task_index = index in the sorted fixture list (stable task identity).
    POS=$(printf '%s\n' "$TASK_LIST" | grep -nxF "$t" | cut -d: -f1 | head -1)
    TASK_INDEX=$(printf '%s\n' "$ALL_TASKS" | grep -nxF "$t" | cut -d: -f1 | head -1)
    [[ -n "$POS" && -n "$TASK_INDEX" ]] || { echo "skip unknown task $t" >&2; continue; }
    tdir="$TASKS_DIR/$t"
    work="$tdir/work-seq-$RUN_ID"
    prompt_file="$tdir/prompt.txt"
    check="$tdir/check.py"
    [[ -f "$prompt_file" && -f "$check" && -d "$tdir/input" ]] \
        || { echo "skip $t: missing prompt.txt/check.py/input" >&2; continue; }

    # Files to hand aider: every regular file under input/, repo-relative.
    local_files=()
    while IFS= read -r f; do local_files+=("${f#./}"); done \
        < <(cd "$tdir/input" && find . -type f ! -path './__pycache__/*' ! -name '*.pyc' | sort)
    ((${#local_files[@]})) || { echo "skip $t: empty input/" >&2; continue; }

    # --resume: skip only cells with a VALID recorded attempt.
    if [[ -n "$SKIP_TASKS" && " $SKIP_TASKS " == *" $t "* ]]; then
        echo "[resume] skip $AGENT/persistent/$t pos=$POS (already in $OUT)"
        continue
    fi

    prompt=$(cat "$prompt_file")
    if [[ $DRY -eq 1 ]]; then
        echo "[dry] $AGENT/persistent/$t pos=$POS hist=$HIST_FILE files=${local_files[*]}"
        continue
    fi

    # Per-cell health gate (local only): never start aider against a
    # not-ready server — load time would pollute wall_s and a dead server
    # would produce api_error cells. The watchdog restarts a dead server
    # during the wait; on timeout abort WITHOUT recording (exit 10, same
    # as the circuit breaker) so --resume retries this cell cleanly.
    if [[ "$AGENT" == "local" ]]; then
        gate_waited=0
        until curl -sf --max-time 3 http://127.0.0.1:8080/health >/dev/null 2>&1; do
            sleep 10; gate_waited=$((gate_waited+10))
            if [[ $gate_waited -ge ${HEALTH_GATE_S:-900} ]]; then
                echo "HEALTH GATE: :8080 not ready after ${HEALTH_GATE_S:-900}s — aborting before $t (resume retries)" >&2
                exit 10
            fi
        done
    fi

    rm -rf "$work"; mkdir -p "$work"
    cp -r "$tdir/input/." "$work/"
    git -C "$work" init -q
    git -C "$work" config user.email ab@local && git -C "$work" config user.name ab
    start=$(date +%s)

    # Persistent session: shared chat history accumulates across tasks.
    # Wake-only injection pinned explicitly (was the agent-context.sh default;
    # pinning keeps the arm stable if the default ever flips again).
    # --hist-cap N bounds history -> aider summarizes past the soft limit.
    log="$tdir/agent-${AGENT}-seq-$RUN_ID.log"
    CAP_ARGS=()
    [[ -n "$HIST_CAP" ]] && CAP_ARGS=(--max-chat-history-tokens "$HIST_CAP")
    CTX_ENV=()
    [[ $NOCTX -eq 1 ]] && CTX_ENV=(AGENT_NO_CONTEXT=1)
    ( cd "$work" && \
      env "${CTX_ENV[@]}" AGENT_WAKE_ONLY=1 $WRAP --message "$prompt" --yes "${local_files[@]}" \
          "${CAP_ARGS[@]}" \
          --chat-history-file "$HIST_FILE" --restore-chat-history \
          </dev/null >"$log" 2>&1 )
    rc=$?
    end=$(date +%s)

    # Per-position snapshot of the accumulated history (drift forensics).
    [[ -f "$HIST_FILE" ]] && { mkdir -p "$HIST_DIR/snapshots"; \
        cp "$HIST_FILE" "$HIST_DIR/snapshots/pos-$TASK_INDEX-$t.md"; }

    crc=0; check_out=$(python3 "$check" "$work" 2>&1) || crc=$?
    check_tail=$(printf '%s\n' "$check_out" | tail -3 | tr '\n' ' ' | cut -c1-200)
    [[ $crc -eq 0 ]] && pass=1 || pass=0
    # "Tokens:" trailer: sent may be '<1k' or '6.5k', received is a raw count.
    tok=$(grep -oE "Tokens: [0-9.]+k? sent, [0-9.]+k? received" "$log" | tail -1 | sed 's/Tokens: //')
    wall_s=$((end-start))
    # api_error only when the run errored AND never completed a request —
    # transient retries that succeed still print "Tokens:". error_kind
    # splits the conflated bucket (same taxonomy as run-ab.sh).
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

    # Context-arm integrity (2026-12-29 voided-run lesson): a context cell
    # whose agent log lacks the wake-cache --read never received OptMem
    # content — that is an infra failure, not a measurement, and must not
    # count as infra_valid. no-context cells skip the check.
    ctxok=1
    if [[ "$NOCTX" != "1" ]] && ! grep -q "memo-wake-cache.md to the chat" "$log" 2>/dev/null; then
        ctxok=0
    fi

    TS="$(date -Is)" RC=$rc PASS=$pass WALL=$wall_s TOK="$tok" APIERR="$apierr" ERRKIND="$errkind" CTXOK="$ctxok" \
    CHECK="$check_tail" AGENT="$AGENT" TASK="$t" POS=$POS TASK_INDEX=$TASK_INDEX \
    HIST_CAP="$HIST_CAP" ORDER_SEED="$ORDER_SEED" NOCTX="$NOCTX" OUT="$OUT" \
    HARNESS="$HARNESS" WAKE="$WAKE" REPO="$REPO" HIST_DIR="$HIST_DIR" \
    python3 - <<'PY'
import json, os
apierr = os.environ["APIERR"] == "true"
toks = os.environ["TOK"]
wall = int(os.environ["WALL"])
fastfail = int(os.environ["PASS"]) == 0 and not toks and wall <= 120 and not apierr
rec = {"ts": os.environ["TS"], "agent": os.environ["AGENT"],
       "condition": "persistent", "task": os.environ["TASK"],
       "position": int(os.environ["POS"]),
       "task_index": int(os.environ["TASK_INDEX"]),
       "hist_cap": os.environ["HIST_CAP"] or None,
       "order_seed": os.environ["ORDER_SEED"] or None,
       "no_context": os.environ.get("NOCTX") == "1",
       "rc": int(os.environ["RC"]), "pass": int(os.environ["PASS"]),
       "wall_s": wall,
       # tokens: null (never "") when the run produced no Tokens: trailer —
       # api_error cells must not look like empty-string measurements.
       "tokens": toks or None, "api_error": apierr,
       "error_kind": os.environ.get("ERRKIND", "none"),
       "context_ok": os.environ.get("CTXOK", "1") == "1",
       "infra_valid": not (apierr or fastfail or os.environ.get("CTXOK", "1") == "0"),
       "model_attempted": not fastfail,
       "check_tail": os.environ["CHECK"],
       "harness": os.environ["HARNESS"], "wake": os.environ["WAKE"],
       "repo": os.environ["REPO"], "history": os.environ["HIST_DIR"]}
open(os.environ["OUT"], "a").write(json.dumps(rec) + "\n")
print(json.dumps(rec))
PY

    # Circuit breaker: abort after FAILFAST_N consecutive no-attempt cells.
    if [[ "$pass" -eq 0 && "$apierr" == "false" && -z "$tok" && "$wall_s" -le "$FAILFAST_WALL_S" ]]; then
        consec_no_attempt=$((consec_no_attempt+1))
    else
        consec_no_attempt=0
    fi
    if [[ "$consec_no_attempt" -ge "$FAILFAST_N" ]]; then
        echo "CIRCUIT BREAKER: $consec_no_attempt consecutive no-attempt cells (last=$t wall=${wall_s}s tok=empty api_error=false pass=0)" >&2
        exit 10
    fi
done <<< "$TASK_LIST"
echo "done -> $OUT (history: $HIST_FILE)"
if [[ $DRY -eq 0 ]]; then touch "$HIST_DIR/.seq-done"; fi
