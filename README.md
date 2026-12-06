# no-reset-ab

A/B and sequential-session evaluation harness for agent context carryover —
does persistent memory/context injection degrade agent performance, and at
what context size?

Motivated by [No Reset (arXiv:2611.41417)](https://arxiv.org/abs/2611.41417):
frontier models tolerate accumulated session context, but small local models
may not. This repo measures it on a real fleet (local llama.cpp 4B +
cloud-hosted gpt-oss-120b) with deterministic graders.

## Design

- **Task suite**: 19 deterministic fixtures in `fixtures/tasks/t*/` —
  single-file edits, bug fixes, multi-file modules, edge-case-heavy specs.
  Each has `input/`, `prompt.txt`, and `check.py` (exit 0 = pass).
- **Arms**:
  - `run-ab.sh` — between-subjects: fresh aider process per cell,
    conditions `minimal | wake | full` (context injection level).
  - `run-seq.sh` — persistent session: one shared `--chat-history-file`
    accumulated across tasks, with `--hist-cap N` (aider summarization),
    `--order-seed N` (counterbalanced order), `--no-context`, `--resume`.
- **Agents**: `local-aider` (Qwen3.5-4B on llama.cpp, CPU) and
  `cloud-aider --provider groq` (gpt-oss-120b).
- **Telemetry**: every cell appends JSONL to `results/` with pass/fail,
  wall time, tokens sent/received, api_error, grader tail, and provenance
  (harness hash, wake-cache hash, git SHA).

## Usage

```bash
./run-ab.sh  --agent local|groq --condition minimal|wake|full \
             [--tasks t01-fizzbuzz,...|all] [--out f.jsonl] [--resume] [--dry-run]
./run-seq.sh --agent local|groq [--hist-cap N] [--order-seed N] \
             [--no-context] [--history-dir DIR] [--out f.jsonl] \
             [--resume] [--dry-run]
./phase7-queue*.sh <tier>   # sequenced batch runs (see script header)
```

`--resume` continues an interrupted run: skips cells already in `--out`
(and reuses the matching chat history for `run-seq.sh`). It does not retry
failures — delete a JSONL record to rerun that cell.

## Layout

```
fixtures/tasks/tNN-name/{input/,prompt.txt,check.py}
results/*.jsonl                  # per-cell records (gitignored)
results/seq-work/<agent>-<ts>/   # chat histories + per-position snapshots
.planning/no-reset-ab/           # task plan, findings, progress
run-ab.sh, run-seq.sh            # runners
phase7-queue*.sh                 # batch queues
```

## Findings (all arms complete, 2026-12-05)

Personal-scale eval — one machine, one local 4B (Qwen3.5-4B on
llama.cpp, CPU-only), one cloud model (gpt-oss-120b via Groq free
tier). N=19 fixtures per arm. Treat numbers as directional, not
statistically powered; the value is the methodology + telemetry, not
the effect sizes.

**Context injection (A/B, 12 tasks):**
- `minimal` and `wake` conditions: 12/12 pass on BOTH agents.
- `full` bundle (~12.7k tokens of bootstrap+program+AGENTS+wake):
  **0/12 on both agents** — context overflow kills small models and
  blows the cloud TPM budget. Wake-only injection is the only viable
  default at this scale.

**Harness-eval suite (19 tasks, prod path):**
- Local 4B: **16/19 pass**, zero quota errors. Real failures cluster
  on hard tasks (t14-ratelimit, t15-csvparse, t17-mergeint).
- Groq: headline 7/19 is a **rate-limit artifact** — 12/19 cells died
  on the ~8k TPM ceiling; all 7 cells that completed passed (7/7).
  Zero genuine task failures observed. Lesson for anyone reading
  cloud-agent eval numbers: quota errors must be split from real
  failures or capability is systematically understated.
- Wall time: local ~6–10x slower per cell but $0 and uninterruptible;
  Groq cannot sustain sequential/batch load at all.

**Persistent sessions (seq arms):**
- Local persistent: 11/11 (truncated arm) and 14/19 no-context;
  wall time asymptotes (~125s -> ~2950s by task 10+), consistent with
  context accumulation cost rather than capability decay.
- Summarization arm (`--hist-cap 4096`): 8/19 — aider's silent
  summarization hurt more than it helped at this model scale.
- Groq seq arms: unusable — 12–19 api_errors per 19-task arm.

**Cost telemetry (added post-hoc):** every summary row now carries
tokens_sent/recv, wall_s_total, and `error_kind`
(rate_limit | ctx_overflow | server | conn). First data: local sent
~2.6x groq's prompt tokens but at $0 — the harness/quota layer, not
model quality, dominated effective outcome. Consistent with
HarnessTax (arXiv:2612.05657).

## Status

All planned arms complete. The project yielded measurement
infrastructure more than a publishable result: harness-eval dev
suite, trajectory telemetry, error-kind split, and a peer-review
errata trail (see `.planning/no-reset-ab/findings.md`). Repo is public
for reference; insights are in findings.md, not the paper.
