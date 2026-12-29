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
- `MEMORY_DIR` must be absolute (or unset) — run-seq resolves relative
  values against the caller's cwd, but the per-cell subshell cd's into
  `work-*/` before launching aider; an unresolved relative path makes
  `memo wake` die and silently empties the wake cache (voided the first
  powered M0/M1 run, 2026-12-29). run-seq now normalizes + warns; keep
  callers absolute anyway.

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
  `tokens`, `api_error`, `error_kind` (rate_limit|ctx_overflow|server|conn_or_badreq|timeout|none), `infra_valid`, `model_attempted`, `check_tail`, `harness`, `wake`, `repo`,
  `history`, `task_index`, `hist_cap`, `order_seed` (v1 records lack these).
- `position` = slot in executed sequence; `task_index` = sorted fixture
  index. With `--order-seed`, position≠task_index by design.
- Every bug fix ships with a regression test in the same change; if the
  bug is an invariant violation (IDs, ordering, determinism), prefer a
  seeded generative property test over a single example. For harness/infra
  bugs, add a check to `tests/infra-invariants.sh` — it encodes every
  hard-won runner contract as an executable assertion (31 checks).
  `tests/property_invariants.py` is the generative companion: seeded
  property tests over resume-skip semantics, order-seed determinism,
  JSONL integrity, grader stub rejection, and the harness-eval
  invalid_reason classifier (extracted and exec'd from the real file).
  Its XFAIL bucket tracks known bugs whose fix is deferred — promote
  XFAIL→hard check when fixed, investigate XPASS immediately.
  Monitoring-only
  fixes (watchdogs, stall detection) count too — see `seq-watchdog.sh`,
  which exists because a 4h silent stall was only observed, never acted on.
- Local seq/local runs on this box: export `LOCAL_AGENT_CTX=4096
  LOCAL_AGENT_MEM=4G` before starting (the 8192/5G defaults swap-thrash;
  ctx 4096 is the config that completed seq-local-sum4096 in 3.4h).
  `seq-watchdog.sh <seq-work-dir> [results.jsonl]` auto-restarts
  llama-server on confirmed stalls — run it alongside any long run.
- `llama-serve ensure` MUST wait for an in-progress load before exiting
  0 — returning early let aider start against a not-ready server and
  fast-fail cells were recorded as `pass:0` (t02–t10 contaminated,
  2026-12-10; rerun queued via `seq-queue-rerun.sh`).
- Detached/systemd launches (2026-12-23): run-seq.sh exports
  `~/.local/bin` on PATH itself and preflights the wrapper binary
  (exit 3 before any cell — the rc=127 class). Smoke loops must call
  `quota_sleep.py <hist-dir>` between rounds: it parses the newest
  agent log and distinguishes RPD (daily) exhaustion from TPM/RPM
  windows; a long window emits `paused_quota_exhausted` and skips
  run-seq rather than burning a doomed round.
- Arm manifest (2026-12-23): `<out>.manifest.json` pins
  agent/wrapper/hist_cap/order_seed/no_context/run_id/tasks_sha per
  OUT file. Drift exits 4; `--allow-arm-drift` overrides explicitly.
  runner_rev is recorded but NOT compared (a runner edit must not
  stall an unattended loop; infra_valid separates pre/post-fix cells).
- Record schema: `tokens` is null (never "") when no Tokens: trailer;
  `no_context` records the --no-context arm per cell.
- Headless sessions have NO user systemd bus: `llama-serve` falls back
  to direct launch (pid/log files under
  `~/.local/share/local-agent/llama-serve/`) — the MemoryMax cgroup cap
  is NOT applied in that mode, so don't run models that don't fit RAM.
  `llama-serve status|stop|logs` work in both modes.
- Fast-fail signature to watch for: `wall_s`≈0, `rc`=1, `tokens`="",
  `api_error`=false, `pass`=0 — a non-attempt, NOT a model failure.
  `--resume` already re-measures infra-invalid cells (api_error or the
  fast-fail signature); count them as contamination, never measurements.
- Circuit breaker: run-seq aborts (exit 10) after FAILFAST_N=3
  consecutive no-attempt cells; health gate aborts (exit 10) if :8080
  isn't ready within HEALTH_GATE_S=900. Both leave the cell unrecorded —
  `--resume` retries it. Watchdog auto-resumes dead runners.
- Pause/resume: `seq-pause.sh` (kills run+aider+watchdog+llama-server,
  frees ~4GB, records state to `results/seq-active.env`) then
  `seq-resume.sh` (restores same ctx/mem, `--resume`s completed cells,
  keeps chat-history). Safe mid-cell — the in-flight cell just reruns.
- Rerun policy: rerun ONLY for infrastructure contamination (cells that
  never got a real attempt — fast-fail, server-down). Never rerun
  `pass:0`/`api_error` results from real attempts; they are the
  measurement. Max one clean rerun per contamination event — a second
  identical failure signature means fix the root cause, not rerun.
- Commits are local-only; the user pushes to GitHub after review.
