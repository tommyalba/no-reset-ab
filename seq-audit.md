# Seq/AB Runner Audit (read-only)

Scope: `run-seq.sh`, `run-ab.sh` (plus `seq-watchdog.sh` / pause-resume / queue-rerun context where relevant). No files modified except this report.

## Verdict

- **Per-cell loop / record / position semantics:** mostly sound; a few resume-binding and schema-consistency bugs.
- **Failure-mode handling:** adequate for clean crashes; weak for "server down / fast-fail / unknown error string" classification and for concurrent/default-run selection.
- **Proposed circuit breaker (`N` consecutive cells with `wall_s<300 AND empty tokens AND api_error=false`):** useful but underspecified; false positives exist. Recommend stricter predicate + `N>=3`.
- **Mid-run abort + `--resume` correctness:** preserved for cell-completion state (append-only JSONL, skip-by-record). Not preserved for history/OUT pairing or in-history side effects.

## 1) Per-cell loop, resume, JSONL, position/task_index

### run-seq.sh

- **Loop structure:** one cell per task in a `while IFS= read -r t` loop over `TASK_LIST` (`run-seq.sh:103-195`). Per cell it builds a fresh `work-seq-$RUN_ID` workspace (`137-140`), runs aider once in a subshell (`152-157`), snapshots history (`161-162`), runs the grader (`164-166`), then appends one JSONL record (`174-194`). `set -uo pipefail` (no `-e`) means cell failures do not abort the run (`27`).
- **Position semantics:** `POS` = slot in executed sequence from `TASK_LIST` (`107`), `TASK_INDEX` = index in sorted fixture list `ALL_TASKS` (`108`). With `--order-seed`, `TASK_LIST` is deterministically shuffled (`77-79`) while `ALL_TASKS` remains sorted (`69-75`) — matches the documented contract. Dry-run prints both-derived `pos` (`133`).
- **Resume skip:** when `--resume` and OUT contains a record matching task+agent+`condition:"persistent"` (`124-129`), the cell is skipped. Fixed-string greps avoid regex pitfalls, but matching is line-fragment based (two independent `grep -F` pipes), not a JSON parse. It also ignores `task_index`, `history`, `hist_cap`, `order_seed`, and pass/fail/api_error — which matches "resume continues a run; it does not retry failures" (`24-26`) but allows cross-run contamination if OUT mixes runs.
- **JSONL writing:** record is constructed by Python with env vars and appended via `open(...,"a").write(json.dumps(rec)+"\n")` (`174-194`). Good: avoids shell interpolation bugs. Risk: no fsync/atomic rename; a kill during write can leave a truncated last line (see §4).
- **Per-cell artifacts:** work dir is deleted/recreated (`137`), so reruns are clean. Log is run-scoped (`147`) but overwritten for the same task within the same run. History snapshot is per `task_index` (`162`) and overwrites on rerun of same task index.
- **Provenance:** captures harness/wake/repo at run start (`63-67`), records `hist_cap/order_seed/history` (`176-191`).

### run-ab.sh

- **Loop structure:** per-task `run_cell` called from loop (`165-168`); each cell creates fresh `work-$RUN_ID` (`98-103`), runs aider (`110-124`), grades (`127-129`), appends JSONL (`146-162`). No `-e`, so failures continue.
- **Resume skip:** fixed-string match on task+agent+condition (`66-70`), independent of result. Correct for AB matrix identity; same cross-run mixing caveat if OUT contains multiple runs.
- **No position/task_index:** expected for AB (schema v1/v2 difference noted in README/AGENTS context); AB records condition but not persistent-position fields.
- **CLI validation bug:** `--condition` accepts `prod` (`34`) but the error message says `minimal|wake|full` (`35`). Accepted-but-misdocumented behavior.

**Concrete bugs / risks (this area):**
- `run-ab.sh:34-35` — validation/message mismatch (`prod` accepted, error text excludes it).
- `run-seq.sh:124-129`, `run-ab.sh:66-70` — resume identity is under-specified (task/agent/condition only). A reused OUT from a different history/order-seed/cap can skip the wrong logical cell.
- `run-seq.sh:53-55`, `run-ab.sh:40-43` — `--resume` default OUT selection picks newest matching filename only; no hash/cap/order-seed binding.
- `run-seq.sh:83-92` — `--resume` history-dir scan picks newest dir containing `chat-history.md` for the agent, not the dir corresponding to OUT. Wrong OUT+history pairing is possible.
- `run-seq.sh:107-109` — unknown task is `continue`d after printing to stderr; run still "completes" and writes final "done" line (`196`) with exit 0. Silent partial execution.

## 2) Failure modes

### Aider crash / nonzero exit

- **Observed handling:** aider rc captured (`157` seq / `124` ab), grader still runs, record still written. This preserves a measurement row even for broken runs.
- **Gap:** pass/fail is grader-only (`166`/`129`); rc is recorded but does not influence pass. A crash that leaves repo in previously-passing state would be recorded as pass=1 (unlikely with fresh workdir, but possible for contaminated workspaces/manual reruns).
- **History side effect:** aider may have appended a partial turn before crashing; seq docs acknowledge this (`21-23`). The next resume reruns the same task cell but keeps history contamination — correctness of the *cell record* is recoverable, correctness of the *persistent-context condition* is not.

### Server down / connection failure / fast-fail contamination

- **Classification:** `api_error` is true only when log matches `RateLimitError|BadRequestError|Request too large|InternalServerError|APIConnectionError` AND no `Tokens: .* received` (`171-172` seq, `137-144` ab).
- **Bug/risk:** connection-refused / server-not-ready / timeout / wrapper-exit signatures may not match these patterns. Result: `api_error=false`, `tokens=""`, `pass=0`, small `wall_s` — exactly the contamination class documented in AGENTS.md ("fast-fail cells were recorded as `pass:0` ... never got a real attempt"). Runner does not distinguish "attempted and failed" from "never attempted".
- **run-seq schema gap:** no `error_kind` field (`179-194`), unlike run-ab (`150-160`). Harder to filter contamination post-hoc.

### Context overflow

- **run-ab:** detects `Request too large` as `api_error=true`, `error_kind=ctx_overflow` (`137-142`). Good.
- **run-seq:** same detection pattern but only boolean `api_error` (`171-172`); no error_kind.
- **Ambiguity:** "Tokens: ... received" suppresses `api_error` (`172`/`138`). This avoids misclassifying successful retries, but also means any request that produced a received-token line before/alongside a later error string is treated as non-api_error. Depends on aider log shape.

### OS sleep / hibernate mid-cell

- **Wall clock:** `wall_s` uses `date +%s` before/after aider (`141`,`158` seq; `107`,`125` ab), so sleep inflates wall time. No monotonic clock.
- **No timeout/heartbeat in runner:** runner waits for aider subshell to finish. A hung aider after wake remains hung. `seq-watchdog.sh` only detects local workdir staleness + llama-server health (`84-123`) and is not integrated into runners; it does not protect groq runs or OS-sleep hangs where server remains "healthy".
- **Resume after sleep-kill:** if process dies mid-cell, no record written; next resume reruns cell. Acceptable.

### Concurrent runs

- **Protected:** run-scoped work dirs and logs (`99,111,147` seq; `50,75,109` ab) prevent workspace/log clobbering. Fixture inputs are read-only copies.
- **Not protected:**
  - same explicit `--out` path: concurrent append + resume grep race; no flock/atomic append protocol (`192` seq, `160` ab).
  - default OUT naming uses second-resolution timestamp (`57` seq, `44` ab) — collision possible within same second.
  - default history dir naming also second-resolution (`90` seq).
  - default resume OUT/history selection scans "newest" globally for agent/condition (`53-55`, `83-92`, `40-43`) — can bind to another concurrent run.
  - `seq-watchdog.sh` takes a single workdir and restarts global llama-server (`65-81`), unaware of other runs; restarting server can perturb concurrent local runs.

### Other concrete failure cases

- `run-seq.sh:152-156` passes `$WRAP` unquoted. Safe only because values are controlled (`local-aider` or `cloud-aider --provider groq`); argument splitting is intentional but fragile if wrapper command ever gains quoted args.
- `run-seq.sh:69` / `run-ab.sh:60` use `ls | grep | sort`; empty/no-match under `pipefail` can yield empty task list silently (no `-e`, but downstream behavior becomes "no cells").
- `run-seq.sh:124-129` assumes JSON field spacing exactly `"task": "$t"` etc.; format drift would disable resume silently.
- Both scripts `rm -rf "$work"` without guarding against empty/unsafe path beyond construction (`137` seq, `98` ab) — currently safe because path is derived from known dirs.

## 3) Circuit breaker proposal

Proposal: abort run after `N` consecutive cells with `wall_s < 300 AND empty tokens AND api_error == false`.

### Verdict: **not safe as written; useful with tighter predicate.**

### False-positive scenarios

1. **Legitimate no-token / format drift:** aider output format changes or wrapper suppresses `Tokens:` line; real attempt completed but token parse is empty. With `api_error=false` and fast wall clock, breaker would abort healthy run.
2. **Check-passing/no-op fast completion:** a cell whose workspace already satisfies the grader (or task becomes trivial/no-edit) could finish quickly with no token line depending on aider behavior; `pass` would be 1 but predicate as stated would still trip before seeing pass.
3. **Very small tasks on fast cloud model:** some real groq cells can complete under 300s; empty tokens is the main guard, but not impossible under log-format changes.
4. **Ambiguous error strings not classified as `api_error`:** timeout, connection refused, model-load 503 surfacing differently, OOM-kill wrapper messages. These are *true positives* for "never got a real attempt" but show the predicate is compensating for incomplete `api_error` classification.
5. **Shared OUT / resumed run edges:** if breaker state is not persisted, a manual restart resets consecutive count; if persisted incorrectly, old failures could trigger early abort. (Proposal unspecified.)
6. **Non-LLM infrastructure failure after aider starts but before token line:** e.g. disk-full on log write, wrapper crash — may produce empty tokens and short wall; abort is reasonable, but cause should be surfaced.

### False negatives / misses

- Server-down cases with `wall_s >= 300` (slow retries/timeouts) would not trip.
- Cases where aider emits a token line but still made no effective attempt (unlikely given current guard) would not trip.
- `api_error=true` fast-fail storms (real rate-limit/ctx overflow) would be ignored by this predicate; maybe desired, but then the run burns quota/time.

### Recommended guard spec

Use a "no real attempt" streak, not just fast+empty:

```text
break_candidate(cell) :=
  tokens == "" &&
  pass == 0 &&
  api_error == false &&
  wall_s <= 120 &&
  !dry_run &&
  !resume_skip
```

Recommended policy:
- **Threshold:** `N_consecutive >= 3` (default). `N=2` for interactive/manual runs only.
- **Wall threshold:** 120s default; make configurable (`--failfast-wall-s`). 300s is too permissive for local fast-fail detection and catches more oddities.
- **Include `pass==0`:** required. Never trip on `pass==1`.
- **Count only executed cells:** skipped `--resume` cells must not increment or reset except "no effect".
- **Break scope:** abort the whole run (`exit 1`) after logging a structured stderr line and (optionally) writing a final JSONL marker record with `error_kind:"infra_no_attempt"` / `aborted_reason:"circuit_breaker"`.
- **Do not mask real API errors:** keep existing `api_error` classification; optionally add a separate breaker for `api_error=true` streaks (e.g. 5 consecutive ctx_overflow/rate_limit) with different messaging.
- **Improve classification first:** extend `api_error`/`error_kind` patterns for connection refused, timeout, 503/loading, "model not found", litellm connection errors; then breaker becomes a backstop, not primary detection.

## 4) Mid-run abort preserves `--resume` correctness?

### Cell-state correctness: **mostly yes**

- **run-seq:** a completed cell is appended before next iteration (`174-194`, loop continues at `103`). Abort before append means no record; rerun will re-execute that cell. Abort after append means skip on resume (`124-129`). This preserves "do not redo completed recorded cells".
- **run-ab:** same pattern (`146-162`, skip at `88-91`).
- **Workspace:** both scripts `rm -rf` and recreate work dir before execution (`137-140` seq, `98-103` ab), so partial files from aborted cell do not leak into next attempt.

### But there are important caveats

1. **Persistent history side effects (seq):** aider may have written partial turn(s) to shared `chat-history.md` before abort. Resume reruns the cell and can append another turn; history no longer represents a clean single-attempt-per-cell transcript. This is known/accepted by design (`21-23`) but breaks strict reproducibility.
2. **No history-file existence guarantee for auto-resume:** `mkdir -p "$HIST_DIR"` happens (`101`) but `chat-history.md` may not exist if abort occurred before aider wrote it. Auto resume looks for dirs containing `chat-history.md` (`85-88`) and will fail to find it unless `--history-dir` is passed explicitly.
3. **OUT/history pairing can drift:** default resume chooses newest OUT and newest history dir independently (`53-55`, `83-92`). After an abort, starting another run creates newer candidates; resuming without explicit `--out`/`--history-dir` can bind mismatched state.
4. **Partial JSONL line risk:** append is a single Python `write()` call, not atomic and not followed by fsync (`192` seq, `160` ab). A crash mid-write can leave a truncated line. `grep -F` resume may still match task fields if they were written, but the file becomes invalid JSONL; downstream analysis will fail. Worse case: no match -> cell reruns and duplicate/truncated records accumulate.
5. **Different resume parameters:** rerunning with different `--tasks`/`--order-seed`/`--hist-cap` changes run semantics. Skip is by task identity only; existing records keep old position/order metadata, so resumed JSONL can mix incompatible run configurations.
6. **Circuit-breaker interaction:** a breaker that exits after a cleanly recorded last cell preserves resume. A breaker that exits mid-cell (or before record append) is equivalent to abort and safe for resume. It must not write a partial record; if it writes a marker record, it should be a complete JSON line.

## Recommended minimal guard spec (if implementing breaker)

- Add counters in both runners: `consec_no_attempt=0`; reset on any executed cell not matching predicate; increment on match.
- Predicate: `[[ $DRY -eq 0 && $apierr == false && $pass -eq 0 && -z "$tok" && $WALL -lt 120 ]]` (or `wall_s <= ${FAILFAST_WALL_S:-120}`).
- After record append, if `consec_no_attempt >= ${FAILFAST_N:-3}`: print `CIRCUIT BREAKER: N consecutive no-attempt cells (last=$t wall=${WALL}s tok=empty api_error=false pass=0)` to stderr and `exit 10`.
- Apply in `run-ab.sh` too (same contamination mode).
- Optionally emit a final JSON marker record before exit for machine-visible cause.
- Keep `--resume` semantics unchanged; do not mark skipped cells as executed.

## Bottom line

The runners already satisfy the core resume contract for completed cells and are careful about stdin, run-scoped artifacts, and provenance. The main operational hazard is **misclassification of infrastructure non-attempts as ordinary `pass=0` cells**, which a circuit breaker can catch, but only if it uses a stricter predicate (`pass==0`, low wall, executed-only, `N>=3`) and the runners also improve error-kind classification. Mid-run aborts are resumable at cell granularity, but not clean for persistent-history integrity or OUT/history pairing.