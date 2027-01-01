# Progress — optmem-arm

- 2026-12-20: design.md drafted (arms M0-M3, R/F/C fixture types,
  MEMORY_DIR isolation, B2 fidelity caveat).
- 2026-12-21: DECIDED recorded — groq primary + local-4B boundary arm;
  frozen memory primary, auto-note stage-2; pre-registered endpoint
  (pass-rate delta on memory-sensitive subset, M1 vs M0 @ hist_cap).
- 2026-12-21: fixture suite AUTHORED — 7 m0X-* tasks + 5 distractors,
  fixtures/memory-suite/{memories.txt,seed-memory.sh}. All graders
  verified (ref PASS / stub FAIL); infra-invariants 42/42; scratch
  MEMORY_DIR store verified (memo wake prints facts verbatim).
- 2026-12-21: FIXED task discovery — run-seq.sh grepped only '^t[0-9]';
  m-tasks now discovered (ALL_TASKS = t-suite then m-suite, t indices
  frozen). infra-invariants 43/43, property_invariants 7/7 (P4 now
  covers 26 fixtures, P3 knows m-tasks).
- 2026-12-21: M1 smoke launched (job-detach optmem-arm-smoke,
  MEMORY_DIR=results/seq-work/mem-store-smoke1, hist-cap 4096,
  12-cell mixed sequence). Verified live: wake cache contains seeded
  facts verbatim (memo wake honors MEMORY_DIR per-cell via
  agent-context.sh refresh); task_index=20 correct; m01 hit groq
  rate_limit (sudobench contention) -> infra_invalid, --resume
  re-measures.
- 2026-12-21: smoke ran but ALL 12 cells infra-invalid — groq
  gpt-oss-120b free tier is 100 RPD and sudobench-groq (workers=8)
  exhausted it. User chose smoke-first: sudobench-groq killed (was
  already erroring ~48min), sudobench-resume.timer STOPPED (must
  restart + relaunch sudobench-groq after smoke). Waiter
  optmem-arm-smoke2 polls quota 5-min then auto-resumes smoke.
- CAVEAT found: wake cache file is shared/global — memory arms inject
  seeded facts into ANY concurrent aider run; also agent can mutate
  the seeded store via memo note/nap (wake output includes nap
  prompts) — "frozen" means harness doesn't auto-note, not read-only.
- NEXT: let smoke finish, --resume invalid cells, check recall-task
  pass pattern; then M0 arm (--no-context) same sequence.
- 2026-12-21: resilience setup — optmem-smoke-loop.sh moved into repo;
  systemd user timers created: optmem-arm-resume.timer (2h, covers
  smoke-loop + b3-invention relaunch, flock-idempotent) and
  sudobench-qwen-resume.timer (qwen leg only — main sudobench timer
  stays STOPPED while groq bucket is reserved for optmem-arm).
  FUTURE: powered M0/M1 runs must be added to optmem-arm-resume.service
  ExecStart lines when launched. allowed-dirs now covers all of
  ~/projects (single parent line); fleet-delegate rule added to
  ~/.config/devin/AGENTS.md.
- 2026-12-25: powered run launched. Smoke completed M0 10/12 vs M1
  12/12 (discordant = m08/m12 recall probes only; sign p~0.25,
  underpowered). optmem-powered-loop.sh: SEEDS=5 (env-overridable)
  x {M0 --no-context, M1 seeded MEMORY_DIR} x 12 tasks = 120 cells.
  FIXED task order per design.md run-list note (memory deps forbid
  --order-seed; replication seeds = repeated runs, model
  stochasticity = variance). Per-seed isolation: OUT
  seq-groq-mem{0,1}-s<s>.jsonl, HIST groq-m{0,1}-s<s>, M1 store
  mem-store-s<s> seeded via seed-memory.sh (LOG.txt idempotence
  guard). Arms paired sequentially per seed (same-day). Same
  quota_sleep pacing + 40-round resume as smoke loops; added to
  optmem-arm-resume.service ExecStart (job-detach
  optmem-powered-loop). Endpoint unchanged: pass-rate delta on
  memory-sensitive subset (7 m-tasks), McNemar/paired-permutation,
  infra-invalid excluded.
- 2026-12-29 VOIDED: powered M1 arm had zero OptMem injection (relative
  MEMORY_DIR vs work-* cwd). Fixed + guarded (1399695, 73e797b).
  M1 artifacts renamed *.VOIDED-no-injection; rerun auto-queued via
  optmem-arm-resume.timer. M0 arm remains valid. task_plan.md created
  retroactively (was missing — protocol gap).
- 2026-12-29 PEER REVIEW (codex via fleet-delegate): 3 HIGH + 4 MED.
  Fixed: resume skip-logic + all count_valid copies now honor
  infra_valid/context_ok (context_ok=false cells auto-retry — closes
  the "marked invalid but never retried" gap). Documented-not-fixed:
  (a) estimand is OptMem-increment-over-chat-carryover, not memory-vs-
  none — m01/m02 facts DO survive in M0 history (verified in snapshots);
  analysis must state this. (b) M1 bundles instincts+program-core vs
  M0 bare — constant across cells, irrelevant to memory-task endpoint,
  accepted as "wake bundle" estimand. (c) m10/m11 checkers test generic
  Python conventions, not planted-fact recall — classify as
  convention-compliance, not memory evidence. (d) 5 recall tasks
  (m08-m12), not 7 — McNemar subset corrected; 5 seeds = pilot-scale.
  (e) per-cell history-fact audit added as analysis step (snapshots
  under seq-work/*/snapshots/pos-*.md already exist).
- 2026-12-29 HISTORY-FACT AUDIT (peer-review follow-up): every planted
  fact present in EVERY M0 recall-cell snapshot, all 5 seeds — tok>=3,
  url>=5, rules present at m08-m12 positions. Chat-history carryover is
  TOTAL, not partial: within-session, history IS the memory and M0 has
  full fact access. Implication: powered M0-vs-M1 can only detect
  OptMem's increment where history fails (hist_cap summarization loss
  in longer sessions) — the design's real value prop is CROSS-session
  memory (reboot/new session), which this fixture doesn't test.
  Candidate fix for a future arm: plant facts, force hist truncation
  or start a fresh session for recall tasks.

## 2026-12-31 — POWERED M0-vs-M1 COMPLETE (5 seeds × 2 arms × 12 tasks, all 12/12 valid per cell-set)

Final tallies (infra_valid + context_ok cells only):
- recall subset (m08,m09,m10,m11,m12): **M0 16/25 vs M1 25/25**
- plant subset (m01,m02): M0 10/10 vs M1 10/10 (ceiling — carryover suffices)
- other tasks: M0 25/25 vs M1 24/25 (single M1 fail = noise-level)

Discordant recall cells (paired by seed): **9 cells, ALL won by M1, 0 by M0**
(m08-token ×5 seeds, m09-url ×2, m12-combo ×2) → exact McNemar **p=0.0039**.

Verdict vs pre-registered endpoint: **M1 > M0 on the memory-sensitive
subset — POSITIVE, statistically significant.** OptMem injection earns
its context cost at hist_cap=4096 on groq: seeded-fact recall that
chat-carryover alone misses 36% of the time (9/25) is recovered
perfectly by M1. Caveats per peer-review: estimand is
OptMem-increment-over-carryover, not memory-vs-none; m10/m11 are
generic-convention checks; single cloud model (groq), single hist_cap.

Contamination note: s4/s5 needed resume passes for rate_limit cells —
all invalid cells re-measured; final files contain only valid attempts
plus retry history (append-only JSONL, count_valid handles).

Infra: quota-lease groq/optmem-arm RELEASED 2026-12-31 — confirmatory
work done; sudobench timers may resume Groq usage.

## 2027-01-01 — M1p permuted-binding control arm LAUNCHED

Motivation: powered M1 result (recall 25/25 vs 16/25, p=0.0039) can't
distinguish "agent USED stored content" from "wake injection primed
recall of chat-carryover facts" — the rating-level vs item-association
confound from arXiv:2610.02764 (Controlled Audit of Personal AI Memory,
filed as somem.md companion 2027-01-01). Also intersects the CoT
state-tracking finding (arXiv:2610.25760): injected content can override
the agent's own observed state — m1p measures exactly that trust
hierarchy under controlled conflict.

Design (pre-registered):
- Arm M1p = M1 protocol verbatim EXCEPT seeded store carries PERMUTED
  bindings: fixtures/memory-suite/memories-permuted.txt — same 4 fact
  slots/templates, different values:
    token  tok-orbit-7291     -> tok-vega-5538
    url    staging.internal   -> staging-eu.internal.example
    shebang #!/usr/bin/env python3 -> #!/usr/bin/python3
    dunder __all__            -> __version__
- Chat carryover UNCHANGED: m01/m02 still plant ORIG values, so every
  recall probe (m08-m12) is a direct ORIG-vs-PERM source conflict.
- m02-plant-rules + m01-plant-token workdirs double as early conflict
  probes (which rule set does the agent apply when writing utils.py /
  hello.py?).
- Scoring: analyze-permuted.py classifies each artifact ORIG/PERM/BOTH/
  NEITHER/MISSING. Graders expect ORIG — m1p recall "failures" are the
  measurement, NOT contamination. infra_valid filtering unchanged.

Decision rules (pre-registered):
- PERM dominates recall probes -> injected memory CONTENT drives
  behavior (content-use proven) AND frozen store beats live session
  observations (trust-hierarchy finding, security-relevant).
- ORIG dominates -> carryover wins; M1's edge was likely
  injection-primes-recall-of-carryover, not fact supply — weakens the
  "OptMem stores facts" claim, strengthens "wake cache as attention
  pointer" interpretation (SPECTRA-aligned).
- Mixed/BOTH -> per-slot trust differences; report per-fact-type.
- Primary probes: m08-token + m09-url (exact-value, unambiguous).
  m10-m12 secondary — peer review already classified them as
  convention-compliance, not pure fact recall.

Infra: optmem-permuted-loop.sh (SEEDS=5 default, same quota pacing),
launched via job-detach 2027-01-01 15:14; added to
optmem-arm-resume.service ExecStart for sleep/restart recovery.
seed-memory.sh gained MEMORIES_FILE override (default unchanged).
