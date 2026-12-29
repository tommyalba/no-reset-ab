#!/usr/bin/env bash
# Powered multi-seed M0-vs-M1 arm for optmem-arm (design.md §Statistics).
#
# Smoke result (2026-12-25): M0 10/12, M1 12/12 — discordant cells exactly
# the planted-fact probes, but n=1 seed is underpowered (sign p~0.25).
# This loop accumulates SEEDS independent replications per arm:
#
#   seed s:  M0 (bare, --no-context)  then  M1 (wake, seeded MEMORY_DIR)
#   arms run sequentially back-to-back -> same-day pairing kills model drift
#
# Order is FIXED (the canonical task list) — memory deps forbid
# --order-seed (m01/m02 plants must precede m08-m12 recalls for M0's
# chat-carryover path). Replication seeds = repeated runs; model
# stochasticity supplies variance (design.md run-list note).
#
# Isolation per arm-seed:
#   OUT  = results/seq-groq-mem{0,1}-s<seed>.jsonl   (append-only, --resume)
#   HIST = results/seq-work/groq-m{0,1}-s<seed>      (fresh chat-history per arm)
#   M1   MEMORY_DIR = results/seq-work/mem-store-s<seed> (fresh seeded store)
#   M0   --no-context, no MEMORY_DIR (matches verified smoke protocol)
#
# Idempotent: every arm-seed checks its OUT for 12 valid cells before
# running; completed arms are skipped. Safe to re-fire via
# optmem-arm-resume.service after sleep/wake or give-up.
#
# Quota: same quota_sleep.py pacing as the smoke loops — RPD windows
# sleep instead of burning doomed rounds.
set -uo pipefail
cd /home/gontommuhammad/projects/no-reset-ab
export PATH="$HOME/.local/bin:$PATH"

SEEDS="${SEEDS:-5}"
MAX_ROUNDS="${MAX_ROUNDS:-40}"
HIST_CAP=4096
TASKS='m01-plant-token,m02-plant-rules,t02-fix-add,t04-flatten,t06-fib,t08-wordcount,t10-reverse,m08-recall-token,m09-recall-url,m10-recall-rules,m11-recall-rules2,m12-recall-combo'
NEED='m01-plant-token m02-plant-rules t02-fix-add t04-flatten t06-fib t08-wordcount t10-reverse m08-recall-token m09-recall-url m10-recall-rules m11-recall-rules2 m12-recall-combo'

count_valid() {  # $1 = OUT path -> prints count of valid cells among NEED
    python3 - "$1" "$NEED" <<'PY'
import json,sys
out,need_s=sys.argv[1],sys.argv[2]
need=set(need_s.split())
valid=set()
try:
    f=open(out)
except FileNotFoundError:
    print(0); sys.exit()
for l in f:
    try: r=json.loads(l)
    except: continue
    if r.get('agent')!='groq' or r.get('condition')!='persistent': continue
    t=r.get('task'); tok=r.get('tokens') or ''; w=r.get('wall_s')
    # infra_valid is authoritative (api_error + fast-fail + context_ok);
    # pre-field records fall back to inline derivation.
    iv=r.get('infra_valid')
    if iv is not None:
        if iv: valid.add(t)
        continue
    ff=(r.get('pass')==0 and not tok and not r.get('api_error') and (w is None or w<=120))
    if not (r.get('api_error') or ff): valid.add(t)
print(len(valid & need))
PY
}

FAILED=()
for s in $(seq 1 "$SEEDS"); do
    for arm in m0 m1; do
        if [[ $arm == m0 ]]; then
            OUT="results/seq-groq-mem0-s${s}.jsonl"
            HIST="results/seq-work/groq-m0-s${s}"
            NOCTX="--no-context"
            MDIR=""
        else
            OUT="results/seq-groq-mem1-s${s}.jsonl"
            HIST="results/seq-work/groq-m1-s${s}"
            NOCTX=""
            # ABSOLUTE path required: run-seq cd's into each task's work-*
            # dir before launching aider, so a relative MEMORY_DIR resolves
            # against the wrong cwd — memo wake dies "No memory at ...",
            # the wake cache empties, and M1 silently gets no OptMem content
            # (this voided the entire first powered run, 2026-12-25..29).
            MDIR="/home/gontommuhammad/projects/no-reset-ab/results/seq-work/mem-store-s${s}"
        fi
        mkdir -p "$HIST" ${MDIR:+"$MDIR"}

        # Seed the M1 store once per seed (idempotent via LOG.txt guard).
        if [[ $arm == m1 && ! -f "$MDIR/LOG.txt" ]]; then
            MEMORY_DIR="$MDIR" ./fixtures/memory-suite/seed-memory.sh >/dev/null \
                || echo "$(date -Is) WARN: seed-memory failed for s$s"
        fi

        valid=$(count_valid "$OUT")
        if [[ $valid -ge 12 ]]; then
            echo "$(date -Is) s$s/$arm already complete ($valid/12) — skip"
            continue
        fi

        for round in $(seq 1 "$MAX_ROUNDS"); do
            valid=$(count_valid "$OUT")
            echo "$(date -Is) s$s/$arm round $round: $valid/12 valid cells"
            [[ $valid -ge 12 ]] && break

            QS=$(python3 quota_sleep.py "$HIST" "${QUOTA_DEFAULT_S:-600}")
            if [[ $QS -gt "${QUOTA_SKIP_RUN_S:-900}" ]]; then
                echo "$(date -Is) s$s/$arm paused_quota_exhausted: window ${QS}s — skipping run-seq"
                sleep "$QS"
                continue
            fi

            if [[ $arm == m1 ]]; then
                MEMORY_DIR="$MDIR" ./run-seq.sh --agent groq --resume $NOCTX \
                    --tasks "$TASKS" --hist-cap "$HIST_CAP" \
                    --history-dir "$HIST" --out "$OUT"
            else
                ./run-seq.sh --agent groq --resume $NOCTX \
                    --tasks "$TASKS" --hist-cap "$HIST_CAP" \
                    --history-dir "$HIST" --out "$OUT"
            fi

            QS=$(python3 quota_sleep.py "$HIST" "${QUOTA_DEFAULT_S:-600}")
            echo "$(date -Is) s$s/$arm quota-sleep ${QS}s"
            sleep "$QS"
        done

        valid=$(count_valid "$OUT")
        if [[ $valid -ge 12 ]]; then
            echo "$(date -Is) s$s/$arm COMPLETE"
        else
            echo "$(date -Is) s$s/$arm INCOMPLETE after $MAX_ROUNDS rounds ($valid/12)"
            FAILED+=("s${s}/${arm}")
        fi
    done
done

if [[ ${#FAILED[@]} -gt 0 ]]; then
    echo "$(date -Is) powered run finished with incomplete arm-seeds: ${FAILED[*]}"
    exit 1
fi
echo "$(date -Is) powered run complete: $SEEDS seeds x 2 arms x 12 tasks"
exit 0
