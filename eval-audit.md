# Eval / Harness Audit (read-only)

Scope: `.audit-tmp/harness-eval`, `.audit-tmp/eval-gate` (copies of `~/.local/bin` tools), `run-seq.sh`, `run-ab.sh` (+ `seq-watchdog.sh`, `seq-queue-rerun.sh`, `seq-pause.sh`, `seq-resume.sh`, `tests/infra-invariants.sh`, `AGENTS.md`, findings/results for evidence). No files modified except this report.

## Verdicts (requested)

1. **Can infrastructure failures be distinguished from genuine model failures in records? — PARTIAL / NO (not reliably post-hoc).**
2. **Does eval-gate/harness-eval mishandle `api_error` records in scoring? — `harness-eval`: YES. `eval-gate`: N/A (does not score harness results).**
3. **Soundness of rerun policy ("rerun only infra contamination, never genuine pass=0")? — SOUND as policy; WEAKLY ENFORCED by tooling.**
4. **Schema gaps preventing post-hoc contamination detection? — YES, several.**

## Evidence (observed signatures)

- **Genuine model failure (local, isolated):** `pass=0, rc=1, api_error=false, error_kind=none, tokens="" , wall_s~130-210s, check_tail=AssertionError...` (`results/hev-local-041925-CONTAMINATED-llama-loading.jsonl` t02-t10; also normal fails like `ab-local-wake-hard` show similar shape but with tokens/check_tail).
- **Fast-fail / server-not-ready infra contamination (local seq, 2026-12-10 incident):** `pass=0, rc=1, api_error=false, error_kind=none` (field absent in seq schema), `tokens=""`, `wall_s~129-157s`, `check_tail=AssertionError` from untouched stub — *same visible signature as genuine fail* (`hev-local-041925...` t02-t10). Only the run context (`CONTAMINATED-llama-loading` filename / operator knowledge / logs) marks it.
- **Local full-context overflow (hard infra/config failure):** `pass=0, rc=0, tokens=None, api_error=None, error_kind=None, wall_s=5-9s` (`results/ab-local-full-20261202-185136.jsonl`) — distinguishable by null telemetry + very short wall + rc=0, but schema is v1/null not explicit.
- **Groq TPM / context hard ceiling (seq persistent):** `pass=0, rc=0, api_error=true, error_kind=None (seq schema has no error_kind), tokens="" , wall_s~74-78s, check_tail=AssertionError` (`results/hev-seq-groq-215555.jsonl` t05+). Distinguishable from genuine fail by `api_error=true` + empty tokens + rc=0 + consistent ~75s, but `error_kind` missing.
- **Groq full-bundle rate-limit (ab, v1):** `pass=0, rc=0, tokens/api_error/error_kind/check_tail=None, wall_s~72-78s` (`results/ab-groq-full-20261202-181847.jsonl`) — old schema loses the reason.
- **Watchdog-restart mid-cell:** no direct labeled record shown; expected ambiguous outcomes (see below).

## 1) Infrastructure vs genuine failure — classification

| Class | Record signature available today | Distinguishable post-hoc? | Notes |
|---|---|---:|---|
| Genuine model fail (check failed) | `pass=0, api_error=false/absent, tokens present OR empty, rc usually 1, check_tail has AssertionError, wall varies` | **Only weakly** | Tokens present is strong evidence of a real attempt; empty tokens is ambiguous. |
| Fast-fail, server not ready / loading race (local) | `pass=0, rc=1, api_error=false, tokens="", wall_s~130s, check_tail=stub AssertionError` | **NO (current schema)** | Matches genuine fail. The actual cause ("llama-server loading, aider never got model") lives only in logs/filename (`hev-local-041925-CONTAMINATED-...`) and AGENTS note. `run-ab.sh` would set `apierr` only on RateLimit/BadRequest/Request-too-large/InternalServerError/APIConnectionError patterns (`run-ab.sh:151-163`); connection-before-ready / litellm fast-fail strings may not match. `run-seq.sh` same detector but no `error_kind` (`run-seq.sh:221-225`). |
| API/context/rate-limit error, no completed request | `api_error=true`, `tokens=""` (no "Tokens: ... received"), `pass=0` | **YES, coarse** | Detected by log grep (`run-ab.sh:151-163`, `run-seq.sh:221-225`). But conflates classes unless `error_kind` present. |
| `api_error` rate_limit vs ctx_overflow vs server vs conn/badreq | `error_kind` in `run-ab.sh` only (`run-ab.sh:156-162`) | **PARTIAL** | `run-seq.sh` emits no `error_kind` (schema drift; `run-seq.sh:241-264` writer has no `error_kind`). Old v1 records have nulls. |
| Watchdog-restart mid-cell | no explicit field; restart happens out-of-band (`seq-watchdog.sh:117-139`, restart loop `163-201`) | **NO** | If aider retries through restart and completes: looks like a slow genuine cell (`api_error` may be false, tokens present). If it dies mid-way: may look like fast-fail/genuine fail or like api_error depending on log strings. Watchdog logs are separate (`seq-watchdog-*.log`), not joined to JSONL. |
| Full-bundle overflow / preflight-style hard fail (v1) | `rc=0, pass=0, tokens/api_error/error_kind=None, very short wall` | **PARTIAL** | Suggestive, but nulls also mean "old schema / recorder crashed before write fields" — ambiguous. |

Key gap: **"aider never made a successful model request" is not the same as "infra error detected by grep"**. The contaminated local-loading case proves the grep misses real infra failures.

## 2) Scoring / gate handling of `api_error`

### `harness-eval` (`.audit-tmp/harness-eval`) — MISHANDLES

- Aggregates score as `pass/total` over all selected cell records with no `api_error` exclusion (`harness-eval:74-80`): `pass=$(python3 -c "import json;print(sum(json.loads(l)['pass'] for l in open('$f')))")`; `total=$(wc -l < "$f")`.
- It *reports* `api_errors` and `error_kinds` (`harness-eval:86-107`, fields `api_errors`, `error_kinds`) but does **not** adjust the headline pass rate or emit a "valid/attempted" denominator.
- It reads the "newest" `hev-*.jsonl` by mtime (`harness-eval:66-69`, `79`) — fine for normal runs, but fragile when contaminated/filtered files coexist; it can pick an unintended file if names/times interleave.
- `--resume` takes the newest matching file globally (`harness-eval:61-65`), no guard against resuming across config hash / mode / condition drift.
- No distinction between "cell not attempted due to infra" and "attempted and failed". A contaminated run like `hev-local-041925-CONTAMINATED-llama-loading` (8 infra fast-fails counted as pass=0) would be scored as 9/19 by the same formula.

**Impact:** infra contamination silently deflates dev scores and can block/approve harness changes on noise (violates the protocol's "measured improvement" premise).

### `eval-gate` (`.audit-tmp/eval-gate`) — NO DIRECT MISHANDLING (different scope)

- `eval-gate` evaluates shadow-route data, outcome health, and eval-identifier leaks (`eval-gate:54-126`). It does **not** read harness eval JSONL and does **not** compute model pass rates.
- Therefore it cannot mishandle harness `api_error` records — but it also provides no gate against promoting on contaminated harness-eval scores. That absence matters operationally.

## 3) Rerun policy soundness

**Policy (AGENTS.md / memory):** rerun only for infrastructure contamination (cells that never got a real attempt — fast-fail, server-down). Never rerun `pass=0`/`api_error` results from real attempts; they are the measurement. Max one clean rerun per contamination event; second identical failure => fix root cause.

**Assessment: SOUND in principle.**
- Correctly separates measurement (model behavior) from invalid trials (no real attempt).
- Correctly forbids rerunning genuine `pass=0` (would bias pass rate upward).
- Correctly treats "api_error from real attempt" as measurement for metered/quota ceilings (groq TPM) — rerunning would hide the real constraint.

**Enforcement gaps / risks:**
- `run-seq.sh --resume` skips any existing record for (task,agent,condition=persistent) (`run-seq.sh:188-195`) — it does not inspect `api_error`/contamination. This means a contaminated record blocks a legitimate clean rerun unless the record/file is manually removed/filtered.
- `run-ab.sh --resume` similarly skips by (task,agent,condition) with no contamination awareness (`run-ab.sh:107-112`, `206-210`).
- `seq-queue-rerun.sh` encodes the policy partially but dangerously:
  - `MODE=fresh` is labeled scientifically correct and is the right default (`seq-queue-rerun.sh:5-15, 50-74`).
  - `MODE=filtered` explicitly violates the stated measurement contract ("leak later-task turns and scramble carryover") yet is easy to select (`MODE=filtered`, `31-56`).
  - filtered mode strips `task_index 1..10 or api_error` (`seq-queue-rerun.sh:36-45`) — this deletes *all* `api_error` records, including genuine quota/ctx-overflow measurements that policy says must not be rerun/erased.
  - It waits for `bash ./run-seq.sh` but not for in-flight aider children except indirectly; also hardcodes `CUR_OUT`/history dir assumptions (`seq-queue-rerun.sh:17-30, 54`).
- No tool marks a record as `contaminated`/`invalid`; contamination is represented by filename suffixes and human notes, which scorers ignore.
- There is no "one clean rerun max" guard in code.

## 4) Schema / detection gaps

### Missing / inconsistent fields

- `error_kind` missing from `run-seq.sh` records (`run-seq.sh:241-264`) but present in `run-ab.sh` (`run-ab.sh:173-186`). Seq-mode cannot distinguish rate_limit vs ctx_overflow vs server vs conn.
- No `attempted` / `model_attempted` / `request_completed` boolean. Current proxy (`tokens` non-empty) is imperfect (a request can complete with odd formatting; empty tokens can also mean genuine no-edit failure).
- No `infra_contaminated` / `valid_for_scoring` field.
- No `run_id`, `config_hash`, `mode`, `condition` consistency key inside seq/ab records (harness-eval summary carries `config_hash`/`mode`, but per-cell JSONL does not). Prevents joining/filtering safely.
- No `watchdog_restart_count` / `watchdog_restart_ts` / `server_ready` / `server_state_at_start`.
- No `log_path` / `log_sha256` / `stderr_tail`; post-hoc diagnosis depends on external log files.
- No `aider_exit_kind` / signal / timeout marker. `rc` alone is ambiguous (aider nonzero for many reasons).
- No `wall_budget_exceeded` / timeout flag (AIDER_TIMEOUT is env-driven; not recorded).
- v1 records have null `tokens/api_error/error_kind/check_tail` (`ab-groq-full`, `ab-local-full`) — indistinguishable from recorder failure.
- `check_tail` is truncated to 200 chars (`run-ab.sh:147-149`, `run-seq.sh:217-219`), enough to see AssertionError but not to prove stub-vs-partial-edit in edge cases.

### Detector gaps

- `api_error` detection is string-grep on log and requires "no `Tokens: ... received`" (`run-ab.sh:151-163`, `run-seq.sh:221-225`). Misses: server-not-ready fast-fail (the 2026-12-10 incident), OOM-kill before pattern, network reset without those strings, aider CLI arg errors, model-load 503 handling paths not matching those tokens.
- `error_kind` classification is coarse and order-dependent (`run-ab.sh:156-162`); "conn_or_badreq" conflates transport failures with malformed requests.
- No check that llama-server was healthy before cell start (runner assumes `llama-serve ensure` contract; contract was previously broken per AGENTS/invariants).
- `harness-eval` has no contamination guard (`.audit-tmp/harness-eval:74-107`).

## Concrete issues (with line numbers)

1. **`harness-eval:74-80,86-107` — score includes infra failures.** `pass`/`total` count every record; `api_errors` only reported. A contaminated record (`pass=0, api_error=false` but infra) is indistinguishable here and counted as model failure.
2. **`harness-eval:61-69,79` — "newest file" selection / resume has no config identity guard.** Can aggregate or resume wrong run; no `config_hash`/mode/condition match.
3. **`run-seq.sh:221-225,241-264` — seq records lack `error_kind` and infra-validity fields.** `api_error` is computed but only coarse; writer omits `error_kind` despite v2 schema expectation.
4. **`run-ab.sh:151-163` / `run-seq.sh:221-225` — false-negative infra detection.** Grep misses server-not-ready/loading-race fast fail (observed contaminated local seq). Result: infra contamination recorded as ordinary `pass=0`.
5. **`run-seq.sh:188-195` / `run-ab.sh:206-210` — `--resume` cannot replace contaminated cells.** Skip is based on task/agent/condition presence only; no `invalid`/`api_error`/`contaminated` override.
6. **`seq-queue-rerun.sh:31-56` — filtered rerun mode violates measurement policy.** Reuses contaminated history context (confounds carryover arm) and deletes `api_error` records (`task_index 1..10 or api_error`) including real measurements.
7. **`seq-queue-rerun.sh:17-30,54` — hardcoded paths / fragile wait.** `CUR_OUT` fixed; waits only for `run-seq.sh` process name.
8. **`seq-watchdog.sh:117-139,163-201` — restarts not attributable to cells.** No JSONL/log join key; mid-cell restart can produce ambiguous "slow success" or ambiguous failure.
9. **Schema drift across versions.** v1 ab-full records contain null `tokens/api_error/error_kind/check_tail` (`results/ab-groq-full-*`, `ab-local-full-*`); seq records omit `error_kind`. Post-hoc filters cannot be uniform.
10. **No contamination marker.** The only contamination signal for the 2026-12-10 incident is filename suffix `CONTAMINATED-llama-loading` and prose in AGENTS/findings; tooling cannot consume it.

## Recommended schema / guard changes (minimal, concrete)

### Schema (v2.1, append-only compatible)

Add fields to every cell record (ab + seq):
- `schema_version`: `2.1`
- `run_id`: stable per invocation (e.g. OUT basename / existing `RUN_ID`)
- `mode`: `ab|seq`
- `error_kind`: enum `none|rate_limit|ctx_overflow|server|conn_or_badreq|timeout|no_attempt|tool_error|unknown` (emit in seq too)
- `model_attempted`: bool (true only when aider completed a model request / emitted token trailer; false when pre-request failure detected)
- `tokens_present`: bool (or keep `tokens` but add explicit bool)
- `infra_valid`: bool (false for known contamination/no-attempt)
- `invalid_reason`: `""|server_not_ready|loading_race|watchdog_restart|oom_kill|timeout|manual_contamination|...`
- `log_path`: relative path to agent log
- `timeout_s`: effective AIDER_TIMEOUT
- `server_health_pre`: `ok|loading|down|unknown` (probe before launch)

Keep existing fields unchanged for backward compat.

### Runner guards

- **Both runners:** before each cell, probe server health for local agent; if not `ok`, record `infra_valid=false, invalid_reason=server_not_ready/loading, model_attempted=false` and fail the cell loudly (or retry with bounded wait) — but never as a normal model fail. (`run-ab.sh` around pre-launch; `run-seq.sh` same.)
- **Both runners:** classify no-token + connection/load/timeout/CLI-error patterns as `error_kind=no_attempt`/`timeout`/`tool_error`; set `api_error=true` (or separate `infra_error`) when no model attempt completed.
- **Both runners:** write `error_kind` in seq (`run-seq.sh:241-264`) and add `run_id/mode/schema_version`.
- **`--resume`:** skip only records where `infra_valid` is not false (or support `--rerun-invalid` that replays invalid cells only). Never silently keep contaminated rows.
- **`seq-queue-rerun.sh`:** remove/disable `MODE=filtered`; default fresh only. Never delete `api_error` measurement rows automatically except when explicitly marked infra-invalid. Add a guard refusing rerun when prior failure signature is unchanged.

### Scoring / gate guards

- **`harness-eval`:** compute `valid_total`, `invalid_total`, `attempted_total`; headline `pass/valid_total` (or `pass/attempted_total`) and separately report contaminated cells. Refuse to score when invalid cells present unless `--include-invalid` is explicit. (`.audit-tmp/harness-eval:74-107`.)
- **`harness-eval`:** bind aggregation to `config_hash`/mode/agent and refuse mixing runs.
- **`eval-gate`:** add a harness-eval freshness/validity gate (e.g., latest summary must have 0 invalid cells; or per-cell JSONL companion checked) before using harness scores for promotion decisions.
- **`tests/infra-invariants.sh`:** add checks: seq writer emits `error_kind`; runners emit `infra_valid`/`model_attempted`; harness-eval excludes invalid rows; rerun script has no filtered mode / no mass api_error deletion.

### Operational

- Mark contaminated result files with a sidecar manifest (JSON) listing invalid cell ids/reasons; do not rely on filename alone.
- Join watchdog restart events to cells by timestamp + run_id/log_path.

## Bottom line

The policy is right, but the current system cannot reliably prove "no real attempt happened" from JSONL alone. The 2026-12-10 contaminated local run is the concrete proof: infra fast-fails were recorded as ordinary `pass=0` (`api_error=false`, no `error_kind`) and were only recognized by human context. `harness-eval` would score such rows as model failures. Fixing this requires an explicit validity/attempt schema plus runner-side health/attempt detection; grep-for-error-strings is insufficient.
