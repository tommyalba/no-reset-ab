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

## Status

Phases 1–6 complete (48-cell A/B + 12-task persistent replication).
Phase 7 in progress: harder suite (t13–t19), summarization arm
(`--hist-cap 4096`), counterbalanced order, no-context arm. See
`.planning/no-reset-ab/findings.md` for the full log including the agy
peer-review errata — headline claims were revised after external review.
