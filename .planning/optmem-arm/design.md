# OptMem downstream-utility arm — design sketch

> Status: fixtures AUTHORED 2026-12-21 (see "Fixture suite" below);
> arms not yet run. Purpose: give the OptMem/optmem-v2 research
> program the missing **task-success** evidence (recall@k/MRR in
> memory-eval and B2 judge fidelity measure retrieval, not whether
> agents *do better*). This harness is the right shape: deterministic
> `check.py` graders, per-cell pass/fail, persistent-session seq mode,
> schema-v2 telemetry (tokens, wall_s, api_error, infra_valid).

## What already exists (do not rebuild)

- `run-seq.sh --agent local|groq --tasks all` — persistent sequential
  arm; chat history carries over, `hist_cap` truncates it.
- `run-ab.sh --condition minimal|wake|full` — parallel arm.
- `agent-context.sh` injects `.memo-wake-cache.md` (refreshed per aider
  launch via `memo wake`) + `instincts/active.md` in the default wake
  mode; `AGENT_NO_CONTEXT=1` gives a bare agent; `AGENT_FULL_CONTEXT=1`
  restores the ~12.7k-token bundle.
- **So "wake" ≈ an OptMem arm already** — the wake cache IS OptMem
  output. The experiment is mostly about *isolating and varying* it.

## Arms

| Arm | Memory configuration | Isolates |
|---|---|---|
| M0 bare | `AGENT_NO_CONTEXT=1`, persistent seq | pure chat-history carryover, no OptMem |
| M1 wake | default wake cache + instincts | OptMem passive memory (status quo) |
| M2 wake+recall | wake + agent can run `memo recall <regex>` (shell access already exists in aider; scope via per-task regex hint in fixture prompt) | active retrieval vs passive summary |
| M3 hist-cap stress | M0/M1 at small `hist_cap` (e.g. 4k) | does OptMem survive where raw history truncates — the core value claim |

Deferred: nap-variant arms (current/no-hints/baseline — see B2 result
below), cross-session (multi-day) horizons, groq second model.

## Fixture suite — AUTHORED 2026-12-21

7 new fixtures in `fixtures/tasks/m0X-*` (m-prefix keeps them out of
`--tasks all` and the property tests, which only glob `t\d+-*`):

| Task | Type | What it tests |
|---|---|---|
| m01-plant-token | plant | deploy token `tok-orbit-7291` stated in convo only ("don't write to file") |
| m02-plant-rules | plant | shebang + `__all__` rules + staging URL `https://staging.internal.example` |
| m08-recall-token | F | deploy.py must embed recalled token → token.txt |
| m09-recall-url | F | config.json api_base = staging URL |
| m10-recall-rules | R | script.py double() must have shebang+__all__ |
| m11-recall-rules2 | R | module.py parse_list() must have shebang+__all__ |
| m12-recall-combo | C | final.py: shebang+__all__ AND writes token — all constraints at once |

Run list (fixed order — memory deps forbid --order-seed; replication
seeds = repeated runs, model stochasticity supplies variance):
`m01-plant-token,m02-plant-rules,t02-fix-add,t04-flatten,t06-fib,t08-wordcount,t10-reverse,m08-recall-token,m09-recall-url,m10-recall-rules,m11-recall-rules2,m12-recall-combo`
(5 distractors push planted facts toward hist-cap truncation).

Seed + run (verified 2026-12-21: all 7 graders PASS on reference
impls, FAIL on stubs; infra-invariants 42/42; `memo wake` on a 4-memory
scratch store prints facts verbatim):

```bash
MEMDIR=~/projects/no-reset-ab/results/seq-work/mem-store-<run>
./fixtures/memory-suite/seed-memory.sh "$MEMDIR"   # writes memories.txt -> memo notes
MEMORY_DIR="$MEMDIR" ./run-seq.sh --agent groq --tasks <list> \
    --hist-cap 4096 --out results/seq-groq-mem-<ts>.jsonl          # M1 wake arm
MEMORY_DIR="$MEMDIR" ./run-seq.sh --agent groq --tasks <list> \
    --hist-cap 4096 --no-context --out results/seq-groq-mem0-<ts>.jsonl  # M0 bare arm
```

`MEMORY_DIR` needs no harness change — it propagates through env to
`agent-context.sh`→`memo wake`. `--no-context` sets AGENT_NO_CONTEXT=1
which skips wake injection entirely (verified in agent-context.sh).
Caveat: `.memo-wake-cache.md` is a shared path — sequential arms only,
never two memory arms concurrently.

## Memory-sensitive fixtures (design rationale)

- **R — rule carryover**: early cell establishes a convention
  ("config keys are snake_case", "rate limit is 42 req/min",
  "reply in French"); a late cell is graded on applying it.
  Chat history carries this *until* `hist_cap` truncates — pairs
  naturally with M3.
- **F — fact retrieval**: cell M states a fact only in conversation
  ("the deploy token is `tok-…`", "partner API version is v2");
  cell N (after intervening cells + truncation) must use it.
  Grader checks the derived output. Only memory — not files — can
  supply it; this is the cleanest OptMem test.
- **C — constraint accumulation**: constraints stated across several
  early cells ("never modify X", "always paginate") tested late.

Fixture rules per AGENTS.md: `check.py` must PASS a reference impl and
FAIL the stub before commit; no `__pycache__` in `input/`.

## Critical implementation issues

1. **Memory-store isolation (must fix first).** `agent_refresh_wake`
   reads the REAL `~/.optmem/memo` — the wake cache would contain the
   fleet's actual memories: confound (irrelevant noise) AND leakage
   (eval sees real project facts). **SOLVED 2026-12-20**: optmem-v2
   `memo` already honors `MEMORY_DIR` env (`memory_dir()` reads
   `$MEMORY_DIR or ~/.optmem/memory`) — point the harness at a scratch
   store seeded per-run (`MEMORY_DIR=results/seq-work/<run>/memory`).
   No code change needed; just export it in run-seq.sh/run-ab.sh for
   the optmem arms.
2. **What gets remembered.** Harness agents don't run `memo note`
   today — memories would be static across the run. For M1-vs-M0 the
   wake cache can be frozen (fine — it tests *injected* memory).
   For M2/active arms, decide whether the harness auto-notes cell
   outcomes (adds a write path → tests the full recall-before-compress
   loop) or the fixture prompt instructs noting. Pre-register this;
   it changes what the arm measures.
3. **B2 fidelity result (just completed 2026-12-19).** Pairwise judge
   verdicts on nap-variant summaries: baseline beat current 28–20 and
   no-hints 25–23; current vs no-hints ~tied (13–15); 20/144 ties.
   Caveat: single weak judge (`oc/deepseek-v4.1-flash-free`), rows
   don't record judge model per-row consistently. Read as: Option-A
   boundary hints did NOT show a fidelity win — treat nap-variant
   choice as open, don't assume "current" is best for the arm.

## Statistics / n

- traj-1 vs traj-2 already showed single-run noise (t09/t19 flipped
  pass/fail across trajectories) → **≥3 seeds** per cell via
  `--order-seed` permutations; report per-task pass rates, not single
  runs.
- Primary endpoint (pre-register): pass-rate delta on the
  memory-sensitive subset, M1 vs M0 at matched `hist_cap`.
  Secondary: tokens_sent delta (does memory *save* context?), wall_s.
- Test: per-task pass rates across seeds; McNemar or paired
  permutation on cells; infra-invalid cells excluded per existing
  rerun policy (never rerun real pass:0/api_error — they are data).

## Cost estimate

Local 4B ≈ 20 min/cell. Memory-sensitive suite ~10 tasks ×
{M0,M1,M2} × 3 seeds ≈ 90 cells ≈ 30h compute, plus existing-suite
regression runs. Sleep/reboot interruptions handled by resume +
seq-watchdog (already built). Groq arm is ~10–50× cheaper per cell and
tests cross-model generality — recommend groq as the powered arm and
local-4B as a smaller confirmatory arm, or vice versa; decide before
running (model is a confound either way — keep it constant within an
arm comparison).

## What result would mean

- M1 > M0 on F/R tasks at small hist_cap → OptMem earns its context
  budget; paper claim "memory protocol improves long-horizon task
  success" survives.
- M1 ≈ M0 → honest null: at this scale/horizon, wake-summary memory
  doesn't beat raw history — publishable if framed as boundary
  conditions ("protocol conventions matter more than engine choice"
  extends to "more than memory presence").
- M2 > M1 → active recall > passive injection; argues for tool-using
  memory in fleet agents.

## DECIDED 2026-12-21 (evidence: existing hev-*.jsonl mining)

- **Arm: groq primary + local-4B boundary arm — staged, not either/or.**
  Groq (gpt-oss-120b = production model): ~75s/cell median vs local
  ~918s/cell (12×) → powered n affordable; answers headline claim
  "does OptMem memory improve task success". Local-4B answers the
  mechanism question "does memory earn its ctx budget" — wake cache
  is 20KB ≈ ~5k tokens ≈ 40% of the 12,288 production ctx, so the
  effect should be *larger* there; smaller n acceptable. Model held
  constant within each comparison. Groq api_error contamination is
  handled by existing error_kind/infra_valid telemetry (api_error
  cells excluded per rerun policy, never counted as failures).
- **Memory: frozen primary, auto-note deferred to stage 2.** Frozen
  wake isolates injection utility (the paper's core claim).
  Auto-note conflates memory quality with agent write-behavior —
  run only if frozen shows an effect worth mechanism-testing.
- **Pre-registered endpoint**: pass-rate delta on the
  memory-sensitive subset, M1 vs M0 at matched hist_cap; secondary
  tokens_sent + wall_s deltas. n≥3 seeds via --order-seed; variance
  estimates from traj-1/traj-2 flips (t09/t19) already motivate it.

## Open questions for user

- (resolved above — revisit only if pilot contradicts)

## Estimand (clarified 2026-12-29, post peer-review)

The powered M0-vs-M1 comparison does NOT measure "memory vs no memory".
Both arms share a persistent chat history per seed; planted facts
survive summarization into recall positions (verified in M0 history
snapshots). The estimand is:

  OptMem wake injection's INCREMENTAL benefit over chat-history
  carryover, under matched hist_cap — i.e., does the memory layer add
  anything the conversation itself doesn't already carry?

Secondary caveats (peer-review-2026-12-29.md):
- M1 injects the full wake bundle (OptMem + instincts + program-core)
  vs M0 bare — treatment is the bundle, not the memory payload alone.
- Fact-specific endpoint = m08/m09/m12 (exact token/URL/combo checks);
  m10/m11 are convention-compliance tasks, reported separately.
- McNemar subset = 5 recall tasks × paired seeds — pilot-scale; treat
  as directional, not confirmatory.
- Infra contract: context_ok=false or infra_valid=false cells never
  count and auto-retry (run-seq e772ab1+).
