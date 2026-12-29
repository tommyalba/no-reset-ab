#!/usr/bin/env bash
# Retry-loop for optmem-arm M0 (bare) smoke: re-run --resume until every
# cell has a VALID record or MAX_ROUNDS hit. Mirrors optmem-smoke-loop.sh
# (the M1 wake arm) with two differences: --no-context (AGENT_NO_CONTEXT=1,
# skips wake/instincts/core injection entirely) and its own history dir +
# OUT file so chat-history carryover cannot leak across arms.
#
# M0 vs M1 at matched hist_cap=4096 isolates OptMem's contribution:
# M1 12/12 pass is uninterpretable without this arm (design.md §arms).
#
# Quota handling (2026-12-23): quota_sleep.py reads the newest agent log
# and distinguishes RPD (daily) exhaustion from rolling TPM/RPM windows.
# A long daily window prints paused_quota_exhausted and skips run-seq
# entirely — retrying 12 cells against an exhausted RPD just burns
# ~15min of litellm retries per round and spams the log.
set -uo pipefail
cd /home/gontommuhammad/projects/no-reset-ab
# systemd user services get a minimal PATH — cloud-aider/local-aider
# live in ~/.local/bin and run-seq invokes them via `env ... $WRAP`
export PATH="$HOME/.local/bin:$PATH"
TASKS='m01-plant-token,m02-plant-rules,t02-fix-add,t04-flatten,t06-fib,t08-wordcount,t10-reverse,m08-recall-token,m09-recall-url,m10-recall-rules,m11-recall-rules2,m12-recall-combo'
OUT=results/seq-groq-mem0-smoke1.jsonl
HIST=results/seq-work/groq-m0-smoke1
mkdir -p "$HIST"
for round in $(seq 1 40); do
    valid=$(python3 - "$OUT" <<'PY'
import json,sys
valid=set()
try:
    f=open(sys.argv[1])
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
need={'m01-plant-token','m02-plant-rules','t02-fix-add','t04-flatten','t06-fib','t08-wordcount','t10-reverse','m08-recall-token','m09-recall-url','m10-recall-rules','m11-recall-rules2','m12-recall-combo'}
print(len(valid & need))
PY
)
    echo "$(date -Is) round $round: $valid/12 valid cells"
    [[ "$valid" -ge 12 ]] && { echo "$(date -Is) M0 smoke complete"; exit 0; }

    # Pre-round quota check: if the last agent log shows a long daily
    # window, sleep it out instead of burning a doomed run-seq round.
    QS=$(python3 quota_sleep.py "$HIST" "${QUOTA_DEFAULT_S:-600}")
    if [[ "$QS" -gt "${QUOTA_SKIP_RUN_S:-900}" ]]; then
        echo "$(date -Is) paused_quota_exhausted: quota window ${QS}s — skipping run-seq this round"
        sleep "$QS"
        continue
    fi

    ./run-seq.sh --agent groq --resume --no-context --tasks "$TASKS" --hist-cap 4096 \
        --history-dir "$HIST" --out "$OUT"
    # Post-round sleep from the FRESH agent logs (captures rate limits
    # this round just hit); falls back to QUOTA_DEFAULT_S.
    QS=$(python3 quota_sleep.py "$HIST" "${QUOTA_DEFAULT_S:-600}")
    echo "$(date -Is) quota-sleep ${QS}s"
    sleep "$QS"
done
echo "$(date -Is) gave up after 40 rounds"
exit 1
