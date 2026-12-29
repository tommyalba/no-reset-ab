# Peer review: optmem-arm measurement chain (codex via fleet-delegate, 2026-12-29)

Reviewer: codex CLI, ~58k tokens, 114s, rc=0. Task brief was ephemeral
(/tmp) — this file preserves the findings verbatim in condensed form.
Raw delegation logged in ~/.local/share/local-agent/trajectories/delegations.jsonl.

## Findings (3 HIGH, 4 MED) — condensed

1. HIGH — M0 chat history carries planted facts into recall positions
   (verified: tok-orbit/URL/rules present in groq-m0-s1/chat-history.md).
   No per-cell check that facts were absent from history.
2. HIGH — M1 could silently run without OptMem and still count complete:
   agent-context.sh empties wake cache on memo failure; count_valid and
   resume filtering ignored context_ok/infra_valid.
3. HIGH — M1 bundles instincts + program-core.md vs M0 bare: treatment is
   "wake bundle", not memory payload alone.
4. MED — hist_cap=4096 does not establish M0 forgot facts (see #1);
   m09 URL recall passed in M0 seeds 1,4 consistent with carryover.
5. MED — checker specificity: m08/m09/m12 test exact planted fact;
   m10/m11 test generic Python conventions (__all__, shebang) passable
   without recall; m12 mixes both.
6. MED — fixed order confounds position with task identity; 5 recall
   tasks (m08-m12), not 7; seeds are paired trajectories not independent
   tasks — pilot-scale evidence for McNemar.
7. MED — quota api_error cells reduce usable M0 data (s5 positions 5-12,
   s3 early); analysis must exclude infra-invalid, show exclusions.

## Dispositions

- #2 FIXED (e772ab1): resume skip-logic + all count_valid copies now
  honor infra_valid/context_ok; context_ok=false cells auto-retry.
  Wake-injection discriminated per-cell via agent-log check.
- #1 DOCUMENTED: estimand is OptMem-increment-over-chat-carryover.
  History-fact audit added as analysis step (snapshots exist).
- #3 DOCUMENTED: wake-bundle estimand; kernel files constant across
  cells, no task-relevant facts, accepted.
- #5 DOCUMENTED: m10/m11 classified convention-compliance, excluded
  from memory-evidence claims; fact-specific endpoint = m08/m09/m12.
- #6 DOCUMENTED: McNemar on m08-m12 (5 tasks), seed-paired analysis.
- #7 ALREADY HANDLED: infra_valid exclusion is the schema contract.

## Bottom line (reviewer)

Rerun is methodologically sound AS an incremental-benefit test after the
infra_valid fixes; it cannot answer memory-vs-no-memory in a persistent-
session design.

Verbatim transcript: ~/.local/share/local-agent/trajectories/delegate-del-20261229-204125-72448-codex.log (181KB, full codex session).
