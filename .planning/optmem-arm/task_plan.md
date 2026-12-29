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
- [ ] M1 rerun with fixed absolute MEMORY_DIR (auto-queued via resume timer)
- [ ] M0-s5 infra-invalid cell retries (8 cells, quota contamination)
- [ ] McNemar discordant-pair analysis on 7-task memory subset — REDO after
      valid M1 data exists (the 4v4/p=1.0 result measured the wrong contrast)
- **Status:** in_progress (M0 valid, M1 voided→rerun pending)
- **Skills:** advanced-evaluation, eval-gate, bug-to-property-test
      (infra-invariants.sh now guards the MEMORY_DIR contract)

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
