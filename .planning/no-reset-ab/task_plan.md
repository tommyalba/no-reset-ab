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

**Status:** ALL PHASES COMPLETE 2026-12-05 — see progress.md + findings.md final analysis; project closed as findings report (repo public, README carries results)

1. Build fixture suite + graders — **complete**
2. Build runner script (`run-ab.sh`) with per-run logging — **complete**
3. Smoke test: 1 task × all 4 cells — **complete** (groq 17s, local 433s, both pass)
4. Full run (48 cells), checkpointed — **complete** (groq+local ×
   minimal/wake/full; full-bundle 0/12 both tiers = bundle-size failure)
5. Analysis: per-tier condition deltas, write findings + verdict —
   **complete** (see findings.md: wake 12/12 both tiers ~2.4-5x wall;
   minimal 12/12; full 0/12 ctx/TPM overflow; bundle SIZE not content)
6. Persistent-session replication (run-seq.sh) — **complete**: local
   12/12 pass w/ latency asymptote 125s→2947s; groq died pos ~6 on
   8000 TPM ceiling (1/9 tail). t12 resumed via --restore-chat-history.
7. Paper decision + extensions — **in_progress**: summarization arm
   RUNNING (groq+local, --hist-cap 4096, 19 tasks, seed-1 order);
   harder fixtures t13-t19 added; seeds 2-3 + no-context arm +
   hard-task ab-wake baseline queued behind current runs;
   deep-research positioning; then academic-pipeline if delta holds.
8. agent-audit calibration (side quest, done 2026-12-04): 29/30 groq;
   auditor catches stealth bugs graders miss. Verdicts advisory-only.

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

## Phase 6 — No Reset replication (persistent sessions)

- run-seq.sh: persistent arm = shared --chat-history-file +
  --restore-chat-history across all 12 tasks in fixed order; fresh work/
  dir per task (new file, accumulated conversation — the fleet regime).
- Baseline = existing ab-{local,groq}-wake runs (fresh-per-task, wake
  injection = new production default).
- Metric: per-position pass + wall_s; degradation signature = pass slope
  and behavioral drift, not just final score.
- Agents: local + groq, launched 2026-12-02 ~21:16.

## Phase 7 — paper decision + handoff state (2026-12-02 late)

Decision: pursue as WORKSHOP PAPER / technical report, not main-track.
Novelty = persistent-session eval on small local models (4B/CPU/8k ctx)
where sessions hit a hard context/TPM ceiling + latency asymptote,
not gradual drift (No Reset regime is frontier models w/ big ctx).

Required before writing:
1. Summarization arm: DONE infra (--hist-cap N -> aider
   --max-chat-history-tokens), RUNNING at cap=4096 both tiers.
2. Harder tasks: DONE — t13-t19 added (LRU cache, rate limiter
   multi-file, quoted CSV parser, token-bucket bugfix, interval merge,
   cart pricing multi-file, word wrap); graders verified vs reference
   impls. Suite now 19 tasks; positions 1-12 comparable to v1 runs.
3. deep-research positioning pass: delta vs No Reset (2611.41417),
   HandsOffBench (2612.01122), DC-Bench (2612.01503).
4. Then academic-pipeline if delta holds.

Compute constraint: local cells now 25-50min at position 10+; a
paper-grade study needs budget planning or cloud-aider arms.

Trace review: CLEAN for t01-t10 (no grader access, no fixture keying;
t07 agent wrote own sortcheck.py = good practice). Recheck t11/t12.

RESOLVED 2026-12-05/06: all phase-7 arms ran to completion
(seq-local-noctx 19/19, ab-local-wake-hard 4/7, hev-local 16/19,
hev-groq 7/19=quota artifact). Paper decision superseded — user
opted for public repo + README findings writeup instead of formal
publication. harness-eval cost telemetry (error_kind, tokens/wall)
added post-hoc for future harness comparisons.
