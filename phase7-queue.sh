#!/usr/bin/env bash
# phase7-queue.sh — sequenced phase-7 runs per tier. Waits for any in-flight
# run-seq/run-ab of the same tier before each step (avoids groq TPM and
# llama-server contention). Launch: nohup ./phase7-queue.sh <local|groq> &
set -uo pipefail
TIER="${1:?usage: phase7-queue.sh local|groq}"
cd "$(dirname "$0")"
HARD="t13-lru,t14-ratelimit,t15-csvparse,t16-tokenbucket,t17-mergeint,t18-cartpricing,t19-wordwrap"

wait_tier() {  # wait until no run of this tier is active
    while pgrep -f "run-(seq|ab)\.sh --agent $TIER" >/dev/null; do sleep 60; done
}

step() { echo "[$(date -Is)] $TIER: $*"; }

# 1. hard-task fresh-per-task baseline (wake injection)
wait_tier
step "ab-wake hard tasks"
./run-ab.sh --agent "$TIER" --condition wake --tasks "$HARD" \
    --out "results/ab-${TIER}-wake-hard-$(date +%Y%m%d-%H%M%S).jsonl" || true

# 2. no-context persistent arm (all 19, seed-1 order)
wait_tier
step "seq no-context persistent"
./run-seq.sh --agent "$TIER" --no-context \
    --out "results/seq-${TIER}-noctx-s1.jsonl" || true

# 3. counterbalanced seed 2, persistent wake (no hist cap)
wait_tier
step "seq persistent seed2"
./run-seq.sh --agent "$TIER" --order-seed 2 \
    --out "results/seq-${TIER}-persistent-s2.jsonl" || true

step "queue done"
