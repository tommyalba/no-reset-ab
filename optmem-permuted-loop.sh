#!/usr/bin/env bash
# Permuted-binding (sham-memory) arm for optmem-arm — the rating-audit
# control (arXiv:2610.02764 companion in ~/docs/notes/somem.md).
#
# M1 injects a frozen OptMem store whose 4 facts EQUAL the values planted
# into chat by m01/m02. Powered result: recall 25/25 vs M0 16/25
# (p=0.0039). Open question: did M1 win by USING stored content, or did
# the wake injection merely prime recall of chat-carryover facts (the
# "rating-level vs item-association" confound)?
#
# This arm runs M1p: identical protocol, but the seeded store carries
# PERMUTED bindings — same 4 fact slots/templates, different values
# (fixtures/memory-suite/memories-permuted.txt). Chat carryover still
# holds the CORRECT values (m01/m02 unchanged), so every recall probe is
# a direct source-conflict:
#
#   agent outputs ORIGINAL value -> chat carryover beat injected memory
#   agent outputs PERMUTED value -> injected memory content drove behavior
#   agent outputs BOTH/neither   -> mixed / no source
#
# Graders still expect ORIGINAL values, so m1p recall cells will "fail"
# whenever the agent trusts its memory — that is the measurement, not a
# bug. Score with analyze-permuted.py (post-hoc artifact inspection),
# not check.py pass/fail.
#
# Arm-seed isolation mirrors optmem-powered-loop.sh:
#   OUT  = results/seq-groq-mem1p-s<seed>.jsonl   (append-only, --resume)
#   HIST = results/seq-work/groq-m1p-s<seed>
#   STORE= results/seq-work/mem-store-s<seed>-perm
#
# Idempotent: skips arm-seeds with 12 valid cells; safe to re-fire via
# optmem-arm-resume.service (job-detach flock makes fires no-ops).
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
    OUT="results/seq-groq-mem1p-s${s}.jsonl"
    HIST="results/seq-work/groq-m1p-s${s}"
    MDIR="/home/gontommuhammad/projects/no-reset-ab/results/seq-work/mem-store-s${s}-perm"
    mkdir -p "$HIST" "$MDIR"

    # Seed the permuted store once per seed (idempotent via LOG.txt guard).
    if [[ ! -f "$MDIR/LOG.txt" ]]; then
        MEMORY_DIR="$MDIR" MEMORIES_FILE=fixtures/memory-suite/memories-permuted.txt \
            ./fixtures/memory-suite/seed-memory.sh >/dev/null \
            || echo "$(date -Is) WARN: seed-memory failed for s$s"
    fi

    valid=$(count_valid "$OUT")
    if [[ $valid -ge 12 ]]; then
        echo "$(date -Is) s$s/m1p already complete ($valid/12) — skip"
        continue
    fi

    for round in $(seq 1 "$MAX_ROUNDS"); do
        valid=$(count_valid "$OUT")
        echo "$(date -Is) s$s/m1p round $round: $valid/12 valid cells"
        [[ $valid -ge 12 ]] && break

        QS=$(python3 quota_sleep.py "$HIST" "${QUOTA_DEFAULT_S:-600}")
        if [[ $QS -gt "${QUOTA_SKIP_RUN_S:-900}" ]]; then
            echo "$(date -Is) s$s/m1p paused_quota_exhausted: window ${QS}s — skipping run-seq"
            sleep "$QS"
            continue
        fi

        MEMORY_DIR="$MDIR" ./run-seq.sh --agent groq --resume \
            --tasks "$TASKS" --hist-cap "$HIST_CAP" \
            --history-dir "$HIST" --out "$OUT"

        QS=$(python3 quota_sleep.py "$HIST" "${QUOTA_DEFAULT_S:-600}")
        echo "$(date -Is) s$s/m1p quota-sleep ${QS}s"
        sleep "$QS"
    done

    valid=$(count_valid "$OUT")
    if [[ $valid -ge 12 ]]; then
        echo "$(date -Is) s$s/m1p COMPLETE"
    else
        echo "$(date -Is) s$s/m1p INCOMPLETE after $MAX_ROUNDS rounds ($valid/12)"
        FAILED+=("s${s}/m1p")
    fi
done

if [[ ${#FAILED[@]} -gt 0 ]]; then
    echo "$(date -Is) permuted run finished with incomplete arm-seeds: ${FAILED[*]}"
    exit 1
fi
echo "$(date -Is) permuted run complete: $SEEDS seeds x 1 arm x 12 tasks"
exit 0
