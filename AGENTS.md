# AGENTS.md — working notes for agents in this repo

## What this is

Experiment harness measuring agent context carryover (persistent sessions,
memory injection, summarization) on a local 4B model vs a cloud model.
NOT a library — scripts + fixtures + JSONL results.

## Before running anything

- Read `.planning/no-reset-ab/task_plan.md` and `findings.md` — the
  findings contain ERRATA from peer review; do not resurrect corrected
  claims (e.g., "latency asymptote" is downgraded, groq tail is 2/9).
- `results/` is gitignored but is the primary data — never delete
  `seq-work/*/chat-history.md` files; they are irreplaceable session state.

## Runner contracts (hard-won, do not regress)

- Every aider invocation MUST have `</dev/null` — the task loop feeds
  stdin via herestring and aider will eat the remaining task list.
- Work dirs and agent logs are run-scoped (`work-<RUN_ID>`,
  `agent-*-<RUN_ID>.log`) because concurrent runs share `fixtures/tasks/`.
- `--agent` accepts only `local|groq`; `--condition` only
  `minimal|wake|full`. `full` requires `AGENT_FULL_CONTEXT=1` — the
  agent-context.sh default is wake-only and silently changes meaning.
- Never edit `run-*.sh` while a run is active — bash reads scripts
  lazily; wait for the run to finish or accept corruption risk.
- Fixture `input/` dirs must stay clean: no `__pycache__`, no `.pyc`
  (runners pass every file under `input/` to aider).
- check.py graders: verify PASS on a reference impl AND FAIL on the stub
  before committing a new fixture.

## Environment

- `local-aider` needs llama-server (auto-started via `llama-serve ensure`,
  5G cgroup cap). CPU inference ~3.5 tok/s prompt processing — local cells
  take tens of minutes; plan compute accordingly.
- `cloud-aider --provider groq` has an ~8k TPM ceiling; bursts produce
  `api_error=true` records (telemetry distinguishes these from real fails).
- Fleet context injection lives in `~/.config/local-agent/agent-context.sh`
  — hash is recorded per record (`harness` field) for provenance.

## Conventions

- One JSONL record per cell; append-only. Schema v2 fields:
  `tokens`, `api_error`, `error_kind` (rate_limit|ctx_overflow|server|conn_or_badreq|none), `check_tail`, `harness`, `wake`, `repo`,
  `history`, `task_index`, `hist_cap`, `order_seed` (v1 records lack these).
- `position` = slot in executed sequence; `task_index` = sorted fixture
  index. With `--order-seed`, position≠task_index by design.
- Commits are local-only; the user pushes to GitHub after review.
