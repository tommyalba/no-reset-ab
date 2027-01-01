# Task Plan: optmem-arm (powered M0 vs M1)

## Goal
Measure whether OptMem wake-injection improves agent task performance vs a
bare (--no-context) arm, on the m-series memory-sensitive fixtures, powered
(groq/gpt-oss-120b) across multiple order seeds.

## Phases

### Phase 1: Smoke validation
- [x] Single-seed smoke (seq-groq-mem-smoke1) — M1 clean 10-vs-12 split
- **Status:** complete
- **Skills:** eval-gate

### Phase 2: Powered multi-seed run (M0 vs M1, 5 seeds × 12 tasks)
- [x] Loop + resume timer infrastructure (optmem-powered-loop.sh,
      optmem-arm-resume.timer every 2h)
- [x] Run executed 2026-12-25..29 — **VOIDED for M1** (see findings)
- [x] M1 rerun with fixed absolute MEMORY_DIR — COMPLETE 2026-12-31:
      recall M0 16/25 vs M1 25/25, discordant 9-0 all M1, McNemar p=0.0039
- [x] McNemar discordant-pair analysis — POSITIVE result recorded
      in progress.md (estimand = OptMem-increment-over-carryover)
- **Status:** complete
- **Skills:** advanced-evaluation, eval-gate, bug-to-property-test
      (infra-invariants.sh now guards the MEMORY_DIR contract)

### Phase 3: Permuted-binding control arm (M1p, 5 seeds × 12 tasks)
- [x] Design + pre-registered decision rules (progress.md 2026-12-31
      entry below; inspired by rating-audit arXiv:2610.02764 — does M1
      use stored CONTENT or merely prime chat-carryover recall?)
- [x] memories-permuted.txt (same 4 slots, permuted values) +
      MEMORIES_FILE override in seed-memory.sh + optmem-permuted-loop.sh
      + analyze-permuted.py (post-hoc artifact classification —
      graders expect ORIG values so check.py pass/fail is NOT the metric)
- [x] Launched 2027-01-01 via job-detach; added to
      optmem-arm-resume.service ExecStart (2h self-resuming)
- [ ] Run to completion (5 seeds, quota-paced alongside sudobench)
- [ ] analyze-permuted.py classification + verdict vs decision rules
- **Status:** in_progress
- **Skills:** advanced-evaluation (placebo/permutation control design)

## Key decisions
- Per-seed private MEMORY_DIR (mem-store-sN) — fleet store stays out of eval
- Fixed task order (memory deps forbid shuffling)
- hist_cap=4096 — bounds chat carryover so memory arm is the differentiator

## Errors
- 2026-12-29: relative MEMORY_DIR in optmem-powered-loop.sh resolved against
  per-task work-* cwd → memo wake died → empty wake cache → M1 ran with ZERO
  OptMem injection for the entire run. Detected by mechanism check (agent
  logs lacked memo-wake-cache.md "Added" line). Fixed: absolute MDIR
  (1399695) + run-seq normalization guard (73e797b) + infra-invariants check.
  M1 artifacts renamed *.VOIDED-no-injection.
