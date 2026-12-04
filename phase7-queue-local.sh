#!/usr/bin/env bash
# phase7-queue-local.sh — TRIMMED local queue (seed-2 dropped per user;
# groq keeps its seed-2 for order-bias check). Waits for tier idle between steps.
set -uo pipefail
TIER=local
cd "$(dirname "$0")"
HARD="t13-lru,t14-ratelimit,t15-csvparse,t16-tokenbucket,t17-mergeint,t18-cartpricing,t19-wordwrap"

wait_tier() {
    while pgrep -f "run-(seq|ab)\.sh --agent $TIER" >/dev/null; do sleep 60; done
}
step() { echo "[$(date -Is)] $TIER: $*"; }

wait_tier
step "ab-wake hard tasks"
./run-ab.sh --agent "$TIER" --condition wake --tasks "$HARD" \
    --out "results/ab-${TIER}-wake-hard-$(date +%Y%m%d-%H%M%S).jsonl" || true

wait_tier
step "seq no-context persistent"
./run-seq.sh --agent "$TIER" --no-context \
    --out "results/seq-${TIER}-noctx-s1.jsonl" || true

step "queue done (seed-2 trimmed for local)"
