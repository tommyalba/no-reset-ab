# Findings — No Reset A/B

## Paper baseline (No Reset, arXiv:2611.41417)

- Sequential tasks in one persistent session: Opus 4.6 / GPT-5.4 hold
  baseline; DeepSeek v4 Pro -5.9pp avg.
- All models: up to 60% fewer output tokens, less exploration under
  carryover.
- Our analog: OptMem wake (~20KB) + bootstrap + program.md injected as
  --read files every aider launch.

## Environment facts

- local-aider: Qwen3.5-4B-Q3_K_M default, llama-server :8080 (ensure via
  llama-serve), ~5-23 tok/s on this box.
- cloud-aider groq: openai/gpt-oss-120b, needs GROQ_API_KEY in
  ~/.config/local-agent/cloud.env (present).
- agent-context.sh emits --read for .memo-wake-cache.md,
  SESSION-BOOTSTRAP.md, program.md, AGENTS.md.

## Results

COMPLETE 2026-12-05 — all arms finished; full analysis in
"harness-eval final analysis" section below + README.md findings.
Headline: groq 7/19 = TPM artifact (7/7 completed passed, 0 real
fails); local 16/19 real pass; wake-only injection 12/12 both;
full bundle 0/12 both. Local fails: t14/t15/t17 hard cluster.

## Interim results (48 cells, 2026-12-02 ~18:52)

| agent | minimal | wake (~5k tok OptMem only) | full (all 4 files) |
|---|---|---|---|
| groq gpt-oss-120b | 12/12 | running | **0/12 — context overflow** |
| local Qwen3.5-4B | 12/12 | running | **0/12 — context overflow** |

- "full" is not a carryover measurement — it is a **hard failure**:
  local: 12,705 tokens > 8,192 ctx (litellm BadRequest); groq: 12,265 >
  8,000 TPM on-demand tier (RateLimit). The current fleet injection
  bundle is *unusable* on both aider tiers.
- minimal = 12/12 on both agents: tasks are within both tiers' ability,
  so any wake/full delta is attributable to context, not task difficulty.
- Added third condition `wake` (AGENT_WAKE_ONLY=1 → only
  .memo-wake-cache.md ~5k tokens): fits both tiers. Running now —
  isolates the OptMem-carryover question from bundle-size overflow.

## Final results (2026-12-02, all 48+24 cells complete)

| agent | minimal | wake | full |
|---|---|---|---|
| groq gpt-oss-120b | 12/12 (155s) | 12/12 (803s) | 0/12 — TPM RateLimitError |
| local Qwen3.5-4B | 12/12 (1084s) | 12/12 (2594s) | 0/12 — ctx BadRequestError |

Verdicts:
- H1 (carryover degrades weak tier): NOT reproduced — wake injection
  preserved 12/12 on both tiers. Caveat: these are fresh-session single
  tasks, not No Reset's sequential-accumulation regime; a true replication
  needs multi-task sessions.
- H2 (bundle too large): CONFIRMED — full bundle is a hard failure on
  both aider tiers, not a soft degradation.
- Wall cost of wake: ~5x groq, ~2.4x local — memory injection is not free.

Action taken: agent-context.sh now defaults aider injection to wake-cache
only; AGENT_FULL_CONTEXT=1 restores the full bundle.

## Phase 6 interim — persistent sessions hit a hard context ceiling

- Bug: position field `${t#t}` broke JSONL writes; fixed (POS counter).
  Affected both seq runs' recording; groq run completed aider-side.
- groq persistent (reconstructed from work-seq dirs + agent logs):
  early tasks pass, then ~t06 onward every request exceeds Groq's
  8000 TPM once chat history accumulates -> "Request too large" hard
  failures, no edits. Valid tail tasks (t04-t12, untouched by the
  accidental local rerun): 1/9 pass. t01-t03 compromised by rerun
  collision, marked unknown.
- Interpretation: the binding constraint on persistent sessions is not
  gradual behavioral drift but a HARD context/TPM ceiling. Fresh-per-
  task never accumulates; persistent dies mid-sequence on metered
  providers. On local (8k ctx) the analogous ceiling is BadRequestError
  unless aider's chat-history summarization engages.
- Next arms to test: persistent + --max-chat-history-tokens cap
  (forced summarization) = the actual mitigation.

## Interim: latency asymptote (local persistent, positions 1-10)

pass 10/10 but wall_s: 399,134,125,139,144,531,641,810,1872,2947.
Superlinear growth after pos 5; consistent with KV/context accumulation
on 8k ctx, 2 threads. Pass-rate unaffected so far — degradation is
cost/latency, not accuracy (yet). groq persistent died of TPM ceiling
~pos 6 instead. Two failure modes, same root: finite context budget.
pos 11: pass, 1431s (variance high; t10 outlier at 2947s).

## FINAL: local persistent complete — 12/12 pass

Full series (seq-local.log): positions 1-12 all pass.
wall_s: 399,134,125,139,144,531,641,810,1872,2947,1431,594*.
*t12 resumed via --restore-chat-history after OOM kill; 594s reflects
single-task context, not comparable to in-sequence cost.

Conclusions (workshop-paper grade):
- Pass rate holds to 12/12 on 4B local even at ~25x latency inflation.
- Degradation mode = latency asymptote, not accuracy drift, on local.
- On metered cloud (groq 8k TPM) the same accumulation is a HARD
  ceiling ~position 6 (1/9 tail). Fresh-per-task resets budget.
- Practical policy: fresh-per-task for metered providers; persistent
  acceptable on local only if latency budget tolerates ~25x by task 10.
- Next arm (paper-worthy): --max-chat-history-tokens summarization.

## agent-audit calibration v1 (groq auditor, 24 labeled cells)

Dataset: 12 verified-pass workspaces (seq-local work-seq) + 12 stub
clones at root commit (no-op fail = dominant real fail mode).
Packet v2 = task + last-commit diff + full file contents + before-change
content + deterministic check.py output w/ exit code.

Result: 23/24 correct. Sole FP: t02-fix-add pass cell — groq gpt-oss-120b
confabulated "missing functions" (subtract/divide/safe_divide/...)
at confidence 0.99, twice, even with before-change content proving
otherwise. Prompt-injection-style fix attempts did not help; this is a
model-capability limit, not a packet bug.

Fixes applied during calibration:
- packet now includes full file contents + before-change + grader
  exit-code label (v1->v2; v1 had 1 additional FP from diff-only view)
- --check flag added; --auditor router added (needs 9ROUTER_* env)

Open: Gemini/cloud auditor rate-limited (daily quota); local auditor
test on t02 pending. Recommendation stands: audit verdicts advisory
only until FP rate measured on harder/partial-fail cells; consider
requiring auditor fail + human confirm for gating.

## Cross-check resolution (2026-12-04)

- Local auditor (Qwen3.5-4B, AGENT_NO_CONTEXT=1) on the disputed t02
  cell: PASS @1.0 — no confabulation. Groq's missing-functions claim
  confirmed as gpt-oss-120b-specific weakness, not packet ambiguity.
- AGENT_NO_CONTEXT=1 now default inside agent-audit auditor call:
  auditors must not inherit fleet memory (independence + ~1-2k token
  savings — local ctx overflowed at 8227>8192 before this fix).
- --auditor router added but UNTESTED: needs 9ROUTER_API_KEY+
  9ROUTER_MODEL env (not yet in cloud.env; 9router models listed incl
  kimi-k2.5, glm-5, qwen3.5-plus via alicode-*).

Calibration bottom line: groq auditor 23/24 on easy-stratum cells,
fail-mode = confident confabulation on minimal files. Advisory-only
until tested on partial-fail/subtle-bug cells; for gating require
verdict=fail AND human confirm, or dual-auditor agreement.

## Calibration v2 — partial-fail cells (2026-12-04)

6 hand-crafted plausible-but-wrong impls (commit-as-agent-output):
order-of-checks bug, missing normalization, inverted bsearch compare
(STEALTH: passes check.py, actually wrong), exponential fib, forgot-
header csvsum, char-reversal instead of word-reversal.

Result: 6/6 detected by groq auditor @0.99 — including the stealth
bsearch bug that the deterministic grader CANNOT see (check.py exit 0
in packet, auditor still failed it on code inspection). This is the
core value proposition confirmed: auditor > grader on subtle bugs.

Fleet bugs found by calibration itself:
- cloud-aider `${9ROUTER_API_KEY:-}` bad substitution — router provider
  AND groq->router failover were both dead code. Renamed to
  ROUTER_API_KEY/ROUTER_MODEL/ROUTER_BASE_URL; ROUTER.md updated.
  Router env still unset — provider remains unconfigured.
- agent-audit packet dumped committed .pyc binaries -> aider
  UnicodeEncodeError crash. Fixed: skip __pycache__/binary exts +
  tr -d nulls.

Updated tally: groq auditor 29/30 labeled cells (1 confabulation FP).

## ERRATA (agy peer review, 2026-12-04 — verdict: flawed)

Verified corrections to earlier claims:
- groq persistent tail is **2/9 pass** (t04+t05 passed), not 1/9.
- Local tokens-sent **plateaus at ~7.0k from t06 on** — aider's
  weak-model summarization was ALREADY silently engaging. The
  "unbounded context accumulation" mechanism is wrong for local;
  wall-time growth is confounded (summarization overhead, system
  variance, pre-OOM memory pressure). "Latency asymptote" claim
  downgraded to "unexplained wall-time inflation, mechanism unclear".
- groq wake ~5x wall = **rate-limit backoff** (8k TPM quota per
  ~6.5k-token request), not inference latency.
- Position is 100% confounded with task identity (fixed t01-t12
  order, roughly increasing difficulty) — "later position" effects
  cannot be separated from task effects.
- Ceiling effect: 12/12 everywhere => H1 unfalsifiable on this suite.
- H3 (token deltas) never measured.

Runner bugs confirmed: `full` condition now silently runs wake
(AGENT_FULL_CONTEXT not set post agent-context.sh flip); no
--agent/--condition validation; unquoted task splitting; Python
heredoc interpolation (the seq-groq JSONL-loss bug); rc masks
API failures; .gitignore misses work-seq/; no resume/checkpoint;
no provenance fields (git SHA, model, context hash) in JSONL.

Surviving claims: bundle-size failure (full 0/12 both tiers) is
real but now explained as ctx/TPM overflow at injection time;
wake-vs-minimal 12/12 both tiers stands (though ceiling-limited);
persistent local 12/12 stands; groq persistent hard-ceiling ~t06
stands (mechanism = cumulative TPM spend, verified).

Minimum fixes before any paper: harder task suite (sub-100% baseline),
counterbalanced order x>=3 seeds, AGENT_NO_CONTEXT arm, runner fixes
above, token/error telemetry in JSONL, per-position history snapshots.

## Runner hardening (2026-12-04, post agy review)

Both runners rewritten; all review-listed runner bugs addressed:

- `--agent`/`--condition` validated (local|groq; minimal|wake|full).
- `full` now sets `AGENT_FULL_CONTEXT=1` explicitly (was silently wake).
- Python heredocs replaced with env-var passing (kills interpolation bugs).
- `--resume` on both scripts: skips cells already in --out; run-seq reuses
  newest seq-work/<agent>-* chat-history.md so the persistent session
  survives crashes (verified: skips t01-t03 against real JSONL).
- Telemetry per record: `tokens` (aider "Tokens: sent/received" line),
  `api_error` (RateLimit/BadRequest/Request-too-large grep — rc=0 no longer
  masks API failures), `harness` (agent-context.sh sha256[:12]), `repo`
  (git HEAD). Old JSONL records lack these fields — treat as schema v1.
- `.gitignore` covers work-seq/, agent-*.log; 55 tracked run artifacts
  untracked via `git rm --cached`.
- run-seq.sh now committed (was untracked).

Still open from review (phase-7 scope, not runner bugs): harder task suite
(sub-100% baseline), counterbalanced order x>=3 seeds, AGENT_NO_CONTEXT arm,
per-position history snapshots.

## Runner hardening round 2 (2026-12-04, agy re-review response)

agy re-review verdict: partial — confirmed round-1 fixes, found 6 new
issues, all addressed in working tree (uncommitted at time of writing):

- tokens regex matched 0/66 real log lines (received unscaled, sent '<1k')
  -> now `[0-9.]+k? sent, [0-9.]+k? received`; verified against live logs.
- api_error false-positived on retried RateLimitError -> now requires
  error pattern AND no "Tokens: ... received" completion line.
- run-seq --resume picked newest seq-work dir even if empty -> scans
  newest->oldest for first dir containing chat-history.md.
- --resume without --out regenerated OUT so nothing skipped -> resume now
  defaults OUT to newest matching results/*.jsonl (both scripts).
- POS shifted on unknown tasks / restarted on subsets -> position now =
  index in full sorted task list (verified: subset resume gives pos 1/4/12).
- check.py output discarded -> check_tail (last 3 lines, 200 chars) recorded;
  pass now from exit code, not output emptiness.
- head -1 blocked multi-file fixtures -> runners copy all of input/ and
  pass every file to aider (enables the harder-suite phase).
- run-seq pins AGENT_WAKE_ONLY=1 explicitly (same silent-default-flip bug
  class as `full`).
- Provenance adds wake-cache hash + repo dirty flag. Usage strings show
  real task names. --flag-without-value guarded (${2:?}).
- Documented: --resume continues, does not retry failures (delete record).

Still open (phase-7, unchanged): harder task suite, counterbalanced
order x>=3 seeds, AGENT_NO_CONTEXT persistent arm, summarization arm,
per-position history snapshots, n=1 seeds.

## Runner hardening round 3 (2026-12-04, agy re-review rounds 2-3)

agy round-2 verdict: partial — all r2 fixes verified on happy path; new
findings fixed in 99a8dd5 + follow-up: dry-run no longer mutates (OUT-dir
mkdir gated, HIST_DIR mkdir gated, workspace setup after dry check),
resume matching is chained grep -F fixed-strings, POS via grep -nxF,
nested input files passed repo-relative, --history-dir flag + "history"
field in seq JSONL, missing input/ guard added. Round-3 verdict: partial
with 2 residual bugs — unconditional OUT-dir mkdir (fixed) and relative
--history-dir resolving inside ephemeral work/ (fixed via realpath -m).
Both verified by dry-run tests. Runner review loop closed at 3 rounds;
residual risk: only happy-path mock testing, no live-cell regression run.

## Phase 7 progress (2026-12-04)

- Suite expanded 12 -> 19 tasks: t13 LRU cache, t14 rate limiter
  (multi-file, injected clock), t15 quoted-CSV parser, t16 token-bucket
  bugfix, t17 interval merge, t18 cart pricing (multi-file), t19 word
  wrap. All graders verified: PASS on reference impl, FAIL on stub.
  Positions 1-12 unchanged (sorted order) -> comparable to v1 data.
- run-seq.sh arms added: --hist-cap N (aider --max-chat-history-tokens),
  --order-seed N (deterministic shuf for counterbalancing), --no-context
  (AGENT_NO_CONTEXT persistent arm), per-position chat-history snapshots
  in <hist-dir>/snapshots/, JSONL fields task_index/hist_cap/order_seed/
  history. position = execution slot; task_index = sorted identity.
- LAUNCHED 19:02: seq-groq-sum4096-s1.jsonl + seq-local-sum4096-s1.jsonl
  (all 19 tasks, cap 4096, seed-1/default order).
- QUEUED: hard-task ab-wake baselines (t13-t19 x local/groq), seeds 2-3,
  no-context persistent arm — sequenced to avoid groq TPM / llama-server
  contention.
- Smoke: groq t01+t13 with cap passed both (26s/61s); t13 not impossible.

## Phase 7 live-fire bugs found by running (2026-12-04)

Two runner bugs only manifest under real concurrent/iterated execution;
agy's "not run-ID scoped" prediction materialized:

1. **stdin-eating while-read**: `while IFS= read` loops feed TASK_LIST via
   herestring; aider inherited stdin and consumed remaining task names ->
   groq run did 1 task then "done". Fixed: `</dev/null` on all aider calls
   in both runners (run-ab had same latent bug post-r3 rewrite).
2. **Shared work-seq/ across agents**: groq+local seq runs launched in
   parallel rm-rf'd each other's per-task workspaces mid-cell
   (getcwd FileNotFoundError, rc=1). Fixed: work dir + agent log now
   suffixed with RUN_ID (basename of HIST_DIR for seq, OUT for ab).
   .gitignore widened to work*/.
3. cc-safety-net blocked `rm -rf` cleanup from home cwd; quarantined
   aborted run dirs to /tmp/ab-quarantine instead.

phase7-queue.sh launched per tier: waits for tier idle, then runs
ab-wake hard baseline -> no-context persistent -> seed-2 counterbalanced.

## Phase 7 queue trim (2026-12-04, user decision)

Local queue trimmed: seed-2 counterbalanced arm DROPPED for local
(~14h saved); groq keeps seed-2 (remote, cheap) so order-bias check
survives on one tier. Local queue now: sum4096 (running) -> ab-wake
hard baseline -> no-context persistent. Rationale: single reversed/
controlled sequence suffices for initial order-bias reduction; local
CPU is the contended resource. phase7-queue-local.sh replaces
phase7-queue.sh local instance (old pid killed; run-seq unaffected).
Pause protocol if user needs CPU: SIGSTOP the run-seq pid; --resume
continues per-cell.

## harness-eval final analysis (2026-12-05, post-restart)

Suite complete: hev-groq-023340 (19 rec) + hev-local-181644 (19 rec),
prod condition. Summary rows in results/harness-eval.jsonl.

### Headline: groq's 7/19 is a quota artifact, not capability

- groq: 12/19 api_error (TPM ceiling), **7/7 pass on completed cells,
  zero real failures**
- local: 16/19 pass, 0 api_error — all failures are genuine task fails
- Only overlap where both completed and diverged: t15-csvparse
  (groq P 287s / local F 1000s) — the one real capability-gap cell
- Local fails: t14-ratelimit, t15-csvparse, t17-mergeint — same hard
  cluster as ab-local-wake-hard (t14,t17) minus t19-wordwrap which
  passed here (758s)

### Wall-time cost (HarnessTax proxy)

local 119–1988s/cell vs groq 23–287s — ~6-10x slower but $0 and
uninterruptible; groq cannot sustain sequential load at all
(seq-groq-*: 12-19 api_error per 19-task arm vs seq-local 0 errors).

### seq/ab arms (context-condition study)

- ab minimal+wake: 12/12 both agents; full: 0/12 both (ctx overflow)
- ab wake-hard: groq 6/7, local 4/7
- seq-local-persistent 11/11 (truncated arm), noctx 14/19,
  sum4096 8/19 with 10 api_error (summarization arm overflow counted
  as api_error — schema note: api_error conflates quota+ctx overflow)

### Consequence for fleet routing

Local 4B is viable for well-scoped single-shot tasks (16/19) but hits
a hard-task ceiling the cloud model clears; groq remains
quota-fragile for sequential/batch work. fleet-run failover order
(agy>gemini>kimi>...>local last) is consistent with this data.

## harness-eval post-adopt-batch-1 (2026-12-08, after fleet harness changes)

Suite complete: hev-local-062812 (19 rec) + hev-groq-170353 (19 rec),
isolated mode, prod injection path, config_hash 4c7f7bebbe067b7a,
label post-adopt-batch-1. Summary rows in results/harness-eval.jsonl.
Contaminated predecessor hev-local-041925 renamed
*-CONTAMINATED-llama-loading (llama-server was still loading; 8 cells
burned as infra-failures, correctly discarded).

### Scores vs 2026-12-05 baseline

- local: **17/19** (was 16/19) — fails: t14-ratelimit (916s),
  t19-wordwrap (822s). t19 passed on Dec-5 (758s) → single-cell
  regression or noise; t14 is a persistent hard cell (failed both runs).
- groq: **18/19** (was 7/19 quota-artifact; 7/7 real passes then) —
  sole fail t14-ratelimit (95s), same hard cell as local. Quota
  recovered; ~21min total wall, 0 api_error.

### Interpretation

- No harness regression from the 2026-12-08 adoption batch
  (SESSION-BOOTSTRAP wake-adjacent prohibition, program.md
  chunk+checkpoint rule, fleet-delegate --expect review gate,
  agent-context/skill changes): local +1, groq at ceiling-minus-hard-cell.
- Cross-agent agreement on t14-ratelimit (both fail) strengthens it as
  a genuine task-difficulty cell rather than agent-specific weakness.
- Local wall-time remains ~10-20x groq per cell but $0 and
  quota-independent; routing conclusion unchanged.

## 2026-12-08 — hev-seq-groq-215555 (seq/persistent, groq): 4/19, infra-limited

19 records; pass only t01–t04. All 15 failures: api_error=true,
error_kind=None, empty tokens, ~75s wall — aider emitted no usable
output once accumulated context hit groq's ~8k TPM ceiling. Consistent
with every prior seq-groq run (persistent-s2 0/19, sum4096 7/22,
noctx 7/19): **persistent sessions are infeasible on groq regardless of
condition**. Isolated groq arm (18/19, hev-groq-170353) remains the only
valid groq measurement. Seq-mode conclusions must come from the local
arm (no TPM limit) — still pending; expect multi-hour runtime.

## 2026-12-11 — delegated audits (seq/watchdog/eval) + response

Three read-only audits landed: `seq-audit.md`, `watchdog-audit.md`,
`eval-audit.md` (repo root). Synthesis → action:

### Implemented now (scripts not in-flight)

- **llama-serve direct-launch fallback** (`~/.local/bin/llama-serve`):
  user systemd bus is absent in headless WSL sessions (`systemd --user`
  cannot start without a PAM session — cgroup delegation fails). Without
  this, `llama-serve ensure` could not start the server at all and every
  cell fast-failed (observed live: t14–t19 recorded wall_s=0 pass=0 —
  purged as non-attempts). Fallback launches llama-server via nohup,
  tracks pid/log under `~/.local/share/local-agent/llama-serve/`;
  status/stop/logs all work. LIMITATION: no MemoryMax cgroup cap in
  direct mode — the phi4 OOM guard is degraded; don't run models that
  don't fit RAM. `stop` now waits for pid death (SIGTERM is deferred
  mid-request) with SIGKILL escalation.
- **seq-resume.sh rewritten**: tri-state ok|loading|down probe (the old
  `curl -sf` treated 503 loading as down — same crash-loop bug class
  ensure fixed), dup-run guard per OUT, arm flags round-trip
  (--tasks/--hist-cap/--order-seed/--no-context), ctx verified against
  running server cmdline, `--dry-run` is now read-only (it previously
  stopped the live server for real — caught and fixed same day).
- **seq-pause.sh rewritten**: records arm flags + LOCAL_AGENT_* env from
  the run's own /proc environ (authoritative vs the old 8192/5G
  fallback that mismatched the live 12288/6G server), kills scoped to
  this run's OUT/history instead of global pkills.
- **seq-queue-rerun.sh**: MODE=filtered removed — it deleted api_error
  measurement rows and reused contaminated history (policy violation).
  Fresh-only; history-dir detection no longer binds the previous dir.
- **run-ab.sh**: --condition error message now lists prod; api_error
  patterns extended (APITimeoutError, Connection refused,
  ServiceUnavailable → new error_kind=timeout); circuit breaker added
  (FAILFAST_N=3 consecutive executed cells with pass==0, empty tokens,
  api_error==false, wall<=120s → exit 10, per seq-audit §3 spec).
- **harness-eval**: score now reports pass/total AND valid/pass_valid/
  invalid+reasons — cells with api_error or the fast-fail signature
  (pass=0, empty tokens, wall<=120s) no longer deflate the pass rate.
  Verified on live data: 13-cell rerun → 12/13, pass_valid 12/12.
- **tests/infra-invariants.sh**: 16→31 checks; new sections encode the
  arm-fidelity, dry-run purity, scoped-kill, direct-mode, circuit-breaker,
  and scoring-validity contracts. All passing.

### Deferred items — ALL SHIPPED 2026-12-11 (post-run edit freeze lifted)

- **run-seq.sh**: circuit breaker (FAILFAST_N=3 consecutive no-attempt
  cells → exit 10), error_kind classification (same taxonomy as
  run-ab.sh), schema v2.1 fields `infra_valid`/`model_attempted`,
  validity-aware --resume skip-set (P1b fixed — infra-invalid cells are
  re-measured, sparse records with missing wall_s treated as non-attempt),
  per-cell health gate (HEALTH_GATE_S=900, aborts without recording),
  .seq-done completion marker.
- **seq-watchdog.sh**: tg_3s recency bound (fresh log required, 120s),
  empty-tg + no-aider + stale = stall (was false-negative healthy),
  restart budget persisted to `<results>.watchdog-restarts` (survives
  watchdog restart — in-memory reset produced "restart #10" vs budget 3),
  dead-runner detection + auto-resume via seq-resume.sh (seq-active.env
  OUT/HIST must match this run; RESUME_COOLDOWN_S=600), exits on
  .seq-done. Port-free wait was already present (24×5s poll).
- RESULTS consumption: not implemented — watchdog still doesn't parse
  results.jsonl; dead-runner + .seq-done cover the practical cases.
  Revisit only if a failure mode needs result-aware decisions.

### Still open (accepted / low priority)

- ensure 300s load cap < watchdog's 15min grace (audit 5.2) — a >5min
  load still exits 1; raise cap or make it env-driven.
- Persistent-history integrity is NOT preserved across mid-run aborts
  (partial turns stay in chat-history.md) — accepted by design.
- OUT/history auto-selection on --resume can bind mismatched pairs —
  always pass explicit --out/--history-dir (seq-resume now does;
  watchdog auto-resume verifies the env matches before launching).

## 2026-12-11 — PREFLIGHT: trajectory-2 replication arm (t1–t19 rerun)

Arm: `run-seq.sh --agent local --tasks all` fresh history dir, same config
as trajectory-1 tail (server ctx=20480, MEM=6G, no hist-cap, no order-seed,
wake-only injection). OUT=`hev-seq-local-replication-<ts>.jsonl`.

**1. Detection** — watchdog 5min loop: stall>25m → triage (health/tg_3s/
aider) → llama-server restart, budget 3/hr PERSISTED; dead-runner →
auto-resume via seq-resume.sh (env-verified, 600s cooldown); .seq-done →
clean exit. run-seq: circuit breaker exit 10 (3 consecutive no-attempt),
health gate exit 10 (:8080 not ready in 900s). Every record self-classifies:
error_kind + infra_valid + model_attempted (schema v2.1).
Watcher-gap accepted: if the watchdog itself dies mid-run, nothing
restarts it — mitigation is operator checks; loss is stall-recovery only,
not data.

**2. Recovery** — `--resume` skips only infra-valid recorded cells
(P1b fixed); invalid cells re-measure; chat-history + pos-N snapshots
survive everything except host death. Host death: OUT jsonl + history dir
+ snapshots on disk survive; in-flight cell reruns on resume.

**3. Contamination** — impossible to record a non-attempt as valid:
api_error or fast-fail signature → infra_valid=false; breaker/gate abort
BEFORE recording (exit 10, cell left unrecorded → resume retries).
harness-eval pass_valid excludes invalid_reason cells at scoring time.

**4. Environment probe (verified 2026-12-11)** — :8080 health ok, ctx=20480,
model Qwen3.5-4B-Q3_K_M direct-mode pid 65789; RAM 7G total/2G avail
(same envelope trajectory-1 completed under, MEM=6G cap); disk 873G free;
no run-seq/watchdog active; seq-resume relaunches run+watchdog pair.

## 2026-12-11 — generative property suite (tests/property_invariants.py)

Every fixed bug class now has either a static check (infra-invariants.sh,
41 checks) or a seeded generative property test. Suite: 7 property groups,
0 xfail (P1b promoted to hard check after the v2.1 fix). First run caught
two real issues:

- **P3 finding — duplicated cell prefix**: `results/seq-groq-sum4096-s1.jsonl`
  contains t01–t03 twice (restart without --resume appended a second
  prefix, 2026-12-04). harness-eval counted every record → inflated
  totals. FIXED at read time: harness-eval now dedups cells by
  (agent,condition,task) keep-first (same semantics as --resume) and
  reports `dupes` in its record. Test freezes the contamination
  signature — any growth fails P3.
- **P1b — resume skips infra-invalid cells**: FIXED 2026-12-11 with
  schema v2.1 — the skip-set is now computed by a validity-aware Python
  predicate (api_error or no-attempt-fastfail → re-measured; sparse
  records missing wall_s also treated as non-attempt). Promoted from
  XFAIL to a hard property check; 30 generative trials pass.

## 2026-12-11 — trajectory-2 replication arm: FINAL

`hev-seq-local-replication-033435.jsonl` — persistent-session seq run,
local 4B (Qwen3.5-4B-Q3_K_M), ctx=20480 mem=6G, 19 tasks one session.

**Result: 16/19 pass, 19/19 infra_valid, 0 contamination.** Wall 7.0h
(avg 22min/cell). Fails: t14-ratelimit (81min — thrash), t15-csvparse,
t19-wordwrap.

**Cross-trajectory comparison (traj-1 rerun-191319 vs traj-2):**

| | traj-1 | traj-2 |
|---|---|---|
| pass | 16/19 | 16/19 |
| wall | 6.0h | 7.0h |
| fails | t09, t14, t15 | t14, t15, t19 |

- **t14-ratelimit + t15-csvparse fail in BOTH** → robust capability
  failures (rate-limiter state machine + CSV edge cases exceed the
  4B's reliable reach in a dirty persistent context), not sampling
  noise. These are the suite's discriminating cells.
- t09/t19 single-run fails → variance band ~±1 cell around 16/19.
- Persistent-session interference did NOT degrade pass rate vs
  isolated expectations — the 4B holds ~84% under context carryover.

**Implications:**
1. Replication confirms traj-1 wasn't a fluke — 16/19 is the stable
   local-persistent operating point for this model+ctx config.
2. t14/t15 are candidates for fixture review: either genuinely hard
   (keep as ceiling probes) or grader artifacts (audit check.py).
3. Infra resilience proven under real duress: WSL reboot @t05 +
   session kill @t17, two clean resumes, zero data loss — the
   seq-active.env + watchdog + --resume chain works as designed.
4. no-reset-ab replication arm CONCLUDES. Remaining open threads:
   memory-eval T1 (unblocked), findings→README sync if numbers change.
