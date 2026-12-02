# No Reset A/B — persistent-session carryover experiment

Goal: test the No Reset (arXiv:2611.41417) hypothesis on our fleet —
does OptMem/context injection degrade weak-tier agents relative to fresh
sessions, while strong tiers hold?

## Hypothesis

H1: `local-aider` (Qwen3.5-4B, small context) performs **worse** with full
fleet context injection (`.memo-wake-cache.md` + bootstrap + program.md +
AGENTS.md ≈ 20KB+) than with minimal context.
H2: `cloud-aider --provider groq` (gpt-oss-120b) shows **no significant
degradation** — matching the paper's strong-model pattern.
H3 (secondary): token/turn usage drops under full context even when
accuracy holds (the paper's "60% fewer tokens" behavior change).

## Design

- **Task suite**: 12 small, deterministically-graded tasks in
  `fixtures/` — single-file edits, small functions, bug fixes. Each has
  a grader script (exit 0 = pass). Chosen to be within local-tier
  capability so degradation is measurable, not floor/ceiling.
- **Conditions** (between-subjects per task, counterbalanced order):
  - `minimal`: aider with no --read context files (raw model only)
  - `full`: current fleet behavior (wake cache + bootstrap + program.md +
    AGENTS.md via agent-context.sh)
- **Agents**: `local-aider` and `cloud-aider --provider groq`.
- **Runs**: 12 tasks × 2 conditions × 2 agents = 48 runs. Local runs are
  slow (CPU, ~5-23 tok/s) — run sequentially, checkpoint after each.
- **Metrics**: pass/fail per grader, wall time, aider-reported tokens if
  available. Log every run to `results/*.jsonl`.

## Phases

**Status:** phase 4 running

1. Build fixture suite + graders — **complete**
2. Build runner script (`run-ab.sh`) with per-run logging — **complete**
3. Smoke test: 1 task × all 4 cells — **complete** (groq 17s, local 433s, both pass)
4. Full run (48 cells), checkpointed — **in_progress** (launched 18:16, groq first)
5. Analysis: per-tier condition deltas, write findings + verdict — pending

## Decisions

- Between-subjects (fresh aider process per run) — matches "session"
  granularity; within-session carryover across tasks is a follow-up.
- groq only for cloud tier (free, already configured); Gemini as backup.
- No 9router cells — free models too weak; would measure floor effects.

## Errors

- 18:05 — aider resolved file args against the *experiment repo* root, not
  the per-task work dir: smoke/full-run cells edited fixture `input/` files
  and committed fixes into them (8 pollution commits). Fixed by `git init`
  inside each `work/` (aider repo-root = work dir) + restoring inputs via
  `git show cfbe517:<path>`; polluted result cells discarded. Lesson:
  per-cell isolation needs its own VCS root, not just a subdirectory.
