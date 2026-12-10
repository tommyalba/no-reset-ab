# Watchdog / Pause / Resume / llama-serve Audit

Read-only static audit + runtime evidence. Scope:

- `seq-watchdog.sh`
- `seq-pause.sh`
- `seq-resume.sh`
- `.audit-tmp/llama-serve` (copy of `~/.local/bin/llama-serve`)

Method: full read of all four files; cross-checked against `run-seq.sh`,
`tests/infra-invariants.sh`, `AGENTS.md`, `.planning/no-reset-ab/findings.md`,
the live `results/seq-watchdog-*.log` files, the live
`results/seq-active.env`, the running systemd unit, and the model server's
journal (`journalctl --user -u llama-serve-p8080`). No files were modified
except this report.

Severity: **H** = can corrupt measurements or defeat the watchdog's purpose;
**M** = wrong behavior in a realistic operating condition; **L** = latent /
fragile / portability.

---

## Verdict summary

| File | Verdict | One-line |
|---|---|---|
| `seq-watchdog.sh` | **Needs work** | Core idea is sound but the health/`tg_3s` gate has both real false positives (slow-but-progressing work, prefill, `/health` timeout) and real false negatives (`tg_3s` is stale/unbounded, idle-hung client, dead runner). Restart budget is in-memory only and the documented 3/hr was demonstrably not enforced in the only recorded production log. |
| `seq-pause.sh` | **Unsafe for resumable experiments** | Captures only agent/out/history/ctx/mem; drops the experimental condition (`--hist-cap`, `--order-seed`, `--no-context`, `--tasks`) and the model/threads. Falls back to wrong defaults when the server is down. Kills processes globally, not scoped to the located `RUN_PID`. |
| `seq-resume.sh` | **Needs work / contaminating** | Re-introduces the exact "503 loading treated as down" bug the `ensure` fix removed; rebuilds the run command with hard-coded `--tasks all` and no arm flags, so it silently resumes the wrong condition. No duplicate-run guard; does not consume `seq-active.env`. |
| `llama-serve` (`ensure`) | **Mostly correct, two gaps** | `WAIT_ONLY` waits for ready (good) but never verifies the up/loading server matches the requested `--ctx/--mem/--model` (wrong-config server silently accepted). The 300 s cap is shorter than the watchdog's own 15 min load grace, and a timeout exits 1 while leaving the unit loading → fast-fails cells (the contamination class again). `--collect` makes the died-check unreliable. |

Overall: the `loading`-vs-`down` distinction is the right fix and is present
in `llama-serve ensure`, but it is **not applied consistently** — `seq-resume.sh`
still uses `curl -sf` (503 = fail = "down"), and neither `ensure` nor
`local-aider` verifies that the healthy server has the config the run
requested. The stall detector's positive/negative errors are dominated by
`tg_3s` being an unbounded, non-timestamped, generation-only signal.

---

## 1. False-positive stall detection (long generation, prefill, sleep)

### 1.1 `tg_3s` is a generation-rate signal, emitted per generated token — prefill is invisible. **H**
`seq-watchdog.sh:58-60` reads the last `tg_3s = …` line. Live journal confirms
`print_timing … n_gen … tg_3s` is printed **once per generated token**
(`n_gen` increments by exactly 1 per line, ~40-85 s apart on this box). During
prompt processing there are **no** `tg_3s` lines. A persistent session that has
accumulated ~12k history tokens spends ~1 h in prefill at ~3.5 tok/s prompt
with zero `tg_3s` output. During that hour:
- `newest_mtime` is stale (aider writes `chat-history.md` at cell end, not
  during prefill), so the 25-min gate fires (`seq-watchdog.sh:88-91`);
- `state=ok`;
- `tg` is the **stale value from the previous generation**.

If that previous value was below 0.5, the watchdog restarts a healthy,
~1 h-long prefill. On a large-context persistent run, slow generation
(0.1-0.4 tok/s) is common, so this is not a corner case. This is the single
most likely false positive.

### 1.2 `tg_3s` has no recency bound; a hung server in the last state is invisible. **H**
`seq-watchdog.sh:59` takes the last `tg_3s` in the journal with no timestamp
check. If the server generates at 4.5 tok/s and then wedges (health still
`ok`, no new tokens, no new log line), the watchdog keeps seeing `tg_3s=4.56`
forever and logs "long generation, waiting" — a **false negative** that is the
same shape as the original 4 h silent stall it was built to stop. The recorded
log shows it only escaped because the sampled value happened to be low
(`tg_3s=0.08`, `tg_3s=0.01`).

### 1.3 Slow-but-progressing generation is killed by the 0.5 threshold. **M**
`seq-watchdog.sh:105` treats any `tg_3s < 0.5` as thrash. The live server right
now is generating with `n_gen` still incrementing (106→113) at `tg_3s=0.01-0.03`.
That is forward progress, but far below 0.5, so the watchdog would restart it
mid-generation. On a 2-thread CPU box with a 12k context, legitimate generation
can sit at 0.1-0.4 tok/s. The threshold is not derived from the run's actual
baseline; there is no "expected throughput for this ctx" and no progress check
(`n_gen` delta) — only an absolute rate.

### 1.4 `/health` 3 s timeout conflates a busy server with a dead one. **M**
`seq-watchdog.sh:46` (`curl -s --max-time 3`) and `llama-serve:78`. `llama.cpp`
is single-event-loop; during heavy prefill/decode the HTTP handler can be
delayed past 3 s under CPU contention. A timeout returns `down` (line 46),
which sets `thrash=1` unconditionally (line 96-97) and restarts a healthy,
busy server. Note the per-cell `local-aider` gate (`~/.local/bin/local-aider:58`)
also uses `curl -sf`, so a busy server at a cell boundary can be torn down.
Watchdog and `ensure` should treat a connection timeout as **unknown**, not
`down`, and require two consecutive failures.

### 1.5 `server_state` matches one exact JSON spell. **L**
`seq-watchdog.sh:47` and `llama-serve:79` require the literal `"status":"ok"`.
Live body is `{"status":"ok"}`, so it works today, but any whitespace/format
change (`{"status": "ok"}`) flips a healthy server to `down` → restart. A JSON
parse (`grep -q '"status"[: ]*"ok"'`) or `jq` would be robust.

### 1.6 Staleness measures history writes, not agent activity. **M**
`seq-watchdog.sh:53-55` scans `HIST_DIR` only (`chat-history.md` + `snapshots/`).
The cell's real work happens in `fixtures/tasks/<t>/work-seq-<RUN_ID>/`, which
is **not** under `WORKDIR`. So "workdir mtime" does not track agent activity at
all: any cell longer than 25 min looks stale regardless of what the agent is
doing, and a busy agent editing files still reads as idle. The health/`tg` gate
is the only thing preventing restart storms; given 1.1-1.3, that gate is weak.

### 1.7 System sleep / WSL restart. **M**
`age_min` (`seq-watchdog.sh:90`) is computed from wall clock (`date +%s`) minus
file mtime (epoch). After a suspend, `age_min` jumps by the sleep duration even
if the cell was mid-flight, so a just-resumed run is instantly "stale". The
comment in the live `results/seq-active.env` — *"Reconstructed after unattended
sleep/WSL restart (seq-pause.sh never ran)"* — is direct evidence this has
already happened. On resume:
- if the VM killed the server, `state=down` → immediate restart (OK);
- if the server survived, the `tg_3s` gate decides, with all the staleness
  problems above. There is no "the machine just woke, give it a few minutes"
  path except the loading grace, which only applies when `state=loading`.

### 1.8 Port-free wait in `restart_llama` has inverted semantics. **M**
`seq-watchdog.sh:71-74`:
```
for _ in 1..24; do sleep 5; curl -sf .../health && : || break; done
```
This **breaks on the first non-200**, i.e. as soon as the server is no longer
*fully healthy*. That is correct only if "not healthy" means "port freed". It
cannot distinguish "port freed" (connection refused) from "old server still
loading/erroring", and — critically — if `llama-serve stop` failed and the old
server is still answering `200`, the loop **never breaks**, burns the full
120 s, then proceeds. `llama-serve ensure` then sees `ok` and exits 0, so
`restart_llama` reports a restart and updates `last_restart` **without having
changed anything** (see 3.3). The wait should loop while the port is *reachable*
(any response), and only proceed when connection is refused.

---

## 2. False-negative cases (real stalls undetected)

### 2.1 Hard hang after a fast generation → stale-high `tg_3s`. **H**
Same root as 1.2. A hard server hang (accepts `/health`, emits no tokens) is
never restarted while the last logged `tg_3s` is ≥0.5. This is the original
4 h-stall failure mode, only partially fixed.

### 2.2 Log-parse failure silently disables the rate signal. **H**
`seq-watchdog.sh:59` → `llama-serve logs` (`llama-serve:135-138`) →
`unit_for_target` (`llama-serve:50-67`) → `journalctl --user -u <unit> -n 100`.
If any link fails (unit under a different `--name`, server started outside
systemd, journal unavailable, or the last 100 lines contain no `tg_3s` after a
quiet/prefill period), `tg` is empty. Empty `tg` + `state=ok` → `thrash=0` →
**"healthy, waiting" forever** (`seq-watchdog.sh:105-111`). There is no log or
alarm when the signal is absent; absence is treated as health.
`-n 100` (in `llama-serve:138`) is also too small: prefill/startup bursts can
easily fill 100 non-`tg` lines.

### 2.3 Server idle because the *client* is hung. **H**
The watchdog only remediates the **server**. If `aider`/`litellm`/the HTTP
client deadlocks or stops retrying while the server is healthy and idle
(`tg` empty, `state=ok`), `seq-watchdog.sh:109-111` waits forever. The 4 h
incident was server-side swap thrash, but this class (client-side hang, network
deadlock, request that never times out on the client) is not covered at all.
`AIDER_TIMEOUT=3600` bounds aider, but nothing detects the gap between "aider
still running" and "aider making progress".

### 2.4 The thing being babysat can be dead and the watchdog never notices. **M**
The loop only checks `[ -d "$WORKDIR" ]` (`seq-watchdog.sh:86`). `HIST_DIR`
persists forever, so if `run-seq.sh` dies, the watchdog keeps running,
sees stale forever, and either waits ("long generation") or restarts the
server pointlessly every hour, **forever**. There is no `pgrep` for
`run-seq.sh` and no "OUT now has N cells, we're done" check (the `RESULTS`
argument is accepted but never read — see `seq-watchdog.sh:25`).

### 2.5 Restart of a manually-started (non-unit) server is a no-op. **M**
If the server was not started under `llama-serve`'s unit, `llama-serve stop`
(`llama-serve:130-133`) exits 1 ("no unit matching"), swallowed by
`|| true` at `seq-watchdog.sh:69`. `ensure` then sees `ok` and exits 0
(`llama-serve:91`). Result: the watchdog "restarts", logs success, marks
`last_restart`, and consumes budget, but the wedged server is untouched.

### 2.6 Restart budget exhaustion is silent and terminal for the run. **M**
`seq-watchdog.sh:117-119` just logs "budget exhausted — manual intervention
needed" and `continue`s. It does not exit non-zero, does not escalate, and the
run stays dead. With the budget reset problems in 3.3-3.4, the practical
failure mode is either "gives up silently" or "unbounded restarts", depending
on process lifetime.

---

## 3. Restart-budget edge cases and clock jumps across suspend

### 3.1 Budget is in-memory only; every watchdog relaunch resets it. **H**
`restart_times=()` at `seq-watchdog.sh:35`. There is no persistence
(confirmed: no restart ledger under `results/`). `seq-resume.sh` and
`seq-queue-rerun.sh` each start a fresh watchdog, resetting the 3/hr budget.
A crash-looping server can therefore exceed 3 restarts/hour across resumes.
The "3 per hour" guarantee only holds inside one watchdog process.

### 3.2 Wall-clock timestamps are not suspend/NTP safe. **M**
All timing uses `date +%s` (`seq-watchdog.sh:38,66,79,90,100,115`). A **forward**
jump (suspend) prunes old restarts and resets the budget — usually benign but
removes protection right when a wake-thrash is most likely. A **backward** jump
(NTP step, manual `date`, WSL clock correction) is worse:
- `cutoff = now - 3600` moves into the past, so old `restart_times` are kept →
  budget can be exhausted indefinitely until the clock catches up;
- `now - last_restart` goes negative → the loading grace
  `[ … -lt 900 ]` (`seq-watchdog.sh:100`) is **always true** → a genuinely
  stuck-loading server is never restarted;
- `age_min` can go negative → `[ "$age_min" -lt "$STALL_MIN" ]`
  (`seq-watchdog.sh:91`) is always true → staleness is never detected.
A single backward step silently disables the watchdog.

### 3.3 A "restart" that doesn't restart still spends budget. **M**
`restart_llama` appends `now` and increments the counter **before** verifying
anything (`seq-watchdog.sh:66-68`), and `ensure` is backgrounded and never
checked (`seq-watchdog.sh:75-79`). If stop failed (2.5) or the server is
still healthy (1.8), the counter still grows. Three such non-events within the
window → budget exhausted → the watchdog stops trying.

### 3.4 The only recorded production log shows the budget NOT enforced. **H (evidence)**
`results/seq-watchdog-223309.log` repeatedly logs
`RESTARTING llama-server … — restart #10` while also printing
`restart budget 3/60m`. Under the committed code (prune at
`seq-watchdog.sh:116`, gate at `:117`) the count can never exceed 3, so a
`#10` is impossible. Either the running binary predated the budget commit
(bash reads scripts lazily — see `AGENTS.md`), or the counter was not pruned as
written. Either way, there is **no regression test that asserts the logged
count stays ≤ `MAX_RESTARTS`**, and the only evidence on disk says it did not.

### 3.5 Prune uses `set -u` empty-array expansion. **L**
`seq-watchdog.sh:116` re-assigns `restart_times` from `"${restart_times[@]}"`
when it may be empty. Verified fine on bash 5.1 (the box) but on bash <4.4 this
errors under `set -u` and (no `-e`) leaves the array as the raw output; a
portability hazard.

### 3.6 Budget can be burned by rapid down/relaunch flapping. **M**
`state=down` sets `thrash=1` with **no grace** (`seq-watchdog.sh:96-97`) — only
`loading` gets the 15-min grace. If `ensure` fails quickly (bad ctx/OOM/cap),
the next 5-min check sees `down` again, restarts again. Three failures in
~15 min exhaust the budget, and then the run is dead for the remainder of the
hour with only a log line (2.6).

### 3.7 Loading grace is a hard 15 min, shorter than a thrash-loaded model. **M**
`seq-watchdog.sh:98-104` assumes load <15 min. Under the memory pressure this
tool exists to handle, a 4B load can exceed that; the watchdog then restarts
mid-load, producing the crash loop the loading branch was meant to prevent.

---

## 4. Pause/resume state loss via `seq-active.env`

### 4.1 The experimental condition is not recorded. **H**
`seq-pause.sh:56-64` writes only `AGENT, OUT, HIST_DIR, CTX, MEM,
DONE_AT_PAUSE`. `run-seq.sh` supports `--hist-cap`, `--order-seed`,
`--no-context`, and `--tasks <subset>`. None are saved, and
`seq-resume.sh:50-59` rebuilds the command as
`--agent … --tasks all --out … --resume --history-dir …` with **no** cap,
seed, or no-context flag. Consequences:
- resuming a summarization arm (`--hist-cap 4096`) silently reverts to
  unbounded history — a different experimental condition;
- resuming a counterbalanced run (`--order-seed N`) silently reverts to sorted
  order, scrambling `position` vs `task_index` mid-run;
- resuming a `--no-context` arm silently re-enables context injection.
This corrupts the measurement, not just convenience.

### 4.2 Model / threads / extra args not recorded. **M**
`seq-pause.sh:45-52` captures `CTX` and `MEM` only. `MODEL` and `--threads`
are not persisted, and `seq-resume.sh:31,37` calls `llama-serve serve` with
defaults, so a run using a non-default model or thread count resumes on the
wrong model/threads. (Latent for this repo, whose model is fixed, but the
state file is presented as complete run state.)

### 4.3 CTX/MEM fall back to wrong defaults when the server is down. **H**
`seq-pause.sh:46-52`: if `LLAMA_PID` is empty, `CTX=8192; MEM=5G` stand. If the
unit name isn't `llama-serve-p8080`, `systemctl show` fails and `MEM` stays 5G
even though `CTX` was read from the process → mismatched pair. This has already
materialized: the live `results/seq-active.env` says `CTX=8192 MEM=5G`, while
the actual running unit (and the watchdog log for the same history dir) is
`-c 12288 mem=6G`. Resuming from that file would start a 8192/5G server for a
12288/6G run — different context window, potential OOM, and a silent config
change under the experiment.

### 4.4 Pause kills processes globally, not the located run. **H**
Despite carefully resolving `RUN_PID` (`seq-pause.sh:29-42`), the kill phase is
unscoped:
- `pkill -f 'seq-watchdog\.sh'` (`:69`) kills every watchdog;
- `pkill -f "run-seq\.sh"` (`:73-74`) kills every seq run;
- `pkill -f 'bin/aider'` (`:79-80`) kills every aider.
With two concurrent runs (the run-scoped work-dir design explicitly supports
this), pausing one destroys the other. The comment at `:76-78` says aider
matching avoids "other runs", but the following `pkill -f 'bin/aider'` does the
opposite.

### 4.5 Cannot pause a run launched without `--out`. **M**
`seq-pause.sh:30-34` requires `--out` in the argv to accept a candidate PID.
`run-seq.sh` auto-generates `OUT` when `--out` is omitted
(`run-seq.sh:51-59`), so such a run has no `--out` in its cmdline and
`seq-pause.sh` reports "no active run-seq.sh found". All current launchers pass
`--out`, but the guard silently excludes a supported invocation.

### 4.6 `seq-active.env` is never consumed/invalidated. **M**
`seq-resume.sh` reads the file but never removes or marks it. A later
`seq-resume.sh` (or a mistaken rerun) will silently re-resume a stale run
(or relaunch a duplicate — see 5.6). The file also has no run-id/pid/arm
fingerprint to detect that it no longer describes the current state.

### 4.7 `source` of the state file is unquoted/unvalidated. **L**
`seq-resume.sh:20` sources the file; values with spaces (a `ROOT` containing
spaces) break path handling, and the file is executable shell content. Local
trust boundary, but not schema-checked.

---

## 5. `llama-serve ensure` WAIT_ONLY path

### 5.1 `ensure` never verifies the server matches the requested config. **H**
`llama-serve:89-97`: on `ok` it exits 0 immediately; on `loading` it waits
(`WAIT_ONLY=1`) and exits 0 when healthy — **without checking `--ctx/--mem/
--model`**. `local-aider:58` only calls `ensure` when `/health` fails, and
`ensure` returns 0 for whatever server is already there. So a stale healthy
server with the wrong context window is silently used for the whole run. This
is the config-drift twin of 4.3 and directly undermines the ctx-controlled
experiment. `seq-resume.sh:27-29` tries to compare ctx, but `ensure` (the
per-cell path) does not, and `local-aider` doesn't either.

### 5.2 300 s cap is shorter than the watchdog's own 15 min load grace. **H**
`llama-serve:107-118` waits at most 300 s then `exit 1` **while leaving the
unit loading**. `local-aider:62-64` treats that exit as failure and `exit 1`;
`run-seq.sh` then records the cell with no `Tokens:` line and no error keyword,
so `api_error=false` and `pass=0` — a **genuine-looking failure** from an
infrastructure slow load. That is exactly the t02-t10 contamination class the
`ensure` fix was meant to close, only shifted from "immediate" to ">5 min".
If loads can exceed 300 s under swap (the watchdog itself allows 900 s), the
contamination recurs.

### 5.3 `--collect` makes the died-check unreliable. **M**
`llama-serve:100-104` uses `systemd-run --collect`; the died-check
(`:112-115`) fires only when `LoadState=loaded` and the unit is inactive. Once
a transient unit exits/fails, `--collect` garbage-collects it and
`LoadState` becomes `not-found`, so the check is skipped and `ensure` waits the
full 300 s before failing — slow, and the "died during load" message rarely
fires in practice. Evidence: the check is only meaningful in the short window
before collection.

### 5.4 `is-active` misclassifies the activating window. **L**
`llama-serve:113` uses `! systemctl --user is-active --quiet "$UNIT"`.
`is-active` is false for `activating`, so there is a (small) window at unit
start where `LoadState=loaded` and the unit is still `activating`, which would
be reported as "died during load". The 1 s pre-check sleep (`:108`) makes this
unlikely but not impossible.

### 5.5 `serve` mode can report success without starting its own unit. **M**
`llama-serve:98-106`: `serve` unconditionally stops the resolved unit and
starts a new one, then the wait loop at `:107` accepts `healthy` from **any**
server on the port. If a non-unit process already holds `:8080`, the new unit
fails to bind, but `healthy "$PORT"` succeeds from the other server → `serve`
exits 0 claiming it started. Same for `seq-resume.sh:31,37` which uses `serve`.

### 5.6 `seq-resume` honors the same 503 bug ensure fixed. **H**
`seq-resume.sh:26` uses `curl -sf`, which returns non-zero on HTTP 503
(`Loading model`) — i.e. it treats **loading as down**. It then takes the
`else` branch (`:35-38`) and runs `llama-serve serve`, which stops the unit and
restarts — killing an in-progress load. This is precisely the crash-loop that
`6e78f0d` fixed inside `ensure`, reintroduced in resume. Resume should use the
`server_state`-style probe (`ok|loading|down`) that both `ensure` and the
watchdog use.

### 5.7 `unit_for_target` port parsing is format-fragile. **L**
`llama-serve:62` matches `grep -q -- "--port $t\b"`. Servers launched with
`--port=8080` (equals form) or `-p 8080` are not found → `stop`/`logs`/
`status` fail, and the watchdog's `latest_tg3s` silently yields empty
(compounds 2.2).

### 5.8 Empty `EXTRA` array under `set -euo pipefail`. **L**
`llama-serve:104` expands `"${EXTRA[@]}"`; fine on bash 5.1 (verified) but a
portability hazard on older bash with `set -u` when `EXTRA` is empty.

### 5.9 Duplicate resume / no concurrency guard. **M**
`seq-resume.sh:56-64` launches `run-seq.sh` unconditionally. If a run is
already active (e.g., a prior resume, or the original run never actually
stopped), two `run-seq.sh` processes append to the same `OUT` and share
`chat-history.md`, interleaving records and corrupting history. `seq-pause.sh`
guards against the reverse case; `seq-resume.sh` should refuse if a matching
`run-seq.sh` is alive.

---

## Missing failure scenarios (not handled anywhere)

1. **Prefill is not observed.** No signal tracks prompt-processing progress;
   only post-generation `tg_3s` exists (1.1). A long prefill is either waited
   out (false "healthy") or killed (false stall) by an unrelated stale value.
2. **Client-side hang with healthy idle server** (2.3): no liveness/progress
   check on `aider`/`litellm`, only on the server.
3. **Runner death not detected** (2.4): watchdog never checks that
   `run-seq.sh` is alive; it will churn forever against a dead runner.
4. **Run completion not detected / server resurrection** (2.4 + 3.4): after the
   OUT reaches all cells, the watchdog keeps running; a later deliberate
   `llama-serve stop` is undone because `state=down → restart`. `RESULTS`
   (`seq-watchdog.sh:25`) is accepted but unused.
5. **Disk full / history-write failure:** `chat-history.md` cannot be written →
   workdir mtime stale forever; server may be idle-healthy → watchdog waits
   forever or restarts pointlessly. `run-seq.sh` would also fail silently.
6. **Slot/request deadlock** (server healthy, one request wedged): invisible
   because `tg_3s` is stale and `/health` is global.
7. **Clock step backward** (3.2): disables staleness and the loading grace and
   can pin the restart budget — a single NTP/manual step silently neuters the
   watchdog.
8. **Suspend during model load (>15 min grace):** watchdog restarts mid-load
   (3.7); resume may simultaneously start another server (`seq-resume.sh:37`).
9. **Wrong model/threads after any restart** (4.2): both the watchdog
   (`seq-watchdog.sh:75-78`) and `seq-resume.sh` restart with defaults; only
   ctx/mem are forwarded, and only by some callers.
10. **Concurrent-run collateral** (4.4, 5.9): pause/resume assume a single run.

---

## Recommended regression tests (extend `tests/infra-invariants.sh`)

These encode the above so they cannot silently regress; several are pure
`grep`/static like the existing checks, others can be `bash -c` simulations.

1. **Budget log invariant:** a simulated run that forces N>MAX_RESTARTS stalls
   must never log `restart #(MAX_RESTARTS+1)`; budget must be prunable and the
   count monotone within the window. (Would have caught the `#10` log.)
2. **`tg_3s` recency:** assert `latest_tg3s` rejects values older than N
   seconds (needs a timestamped parse, e.g. `journalctl -o short-iso` and
   compare to `date`). Fails today by construction.
3. **Empty-`tg` != healthy:** assert that a missing/unparseable `tg_3s` never
   results in "healthy, waiting" when `state=ok` and workdir stale (i.e., the
   code must fall back to a progress signal or restart).
4. **503 is not down:** assert `seq-resume.sh` uses the tri-state
   `ok|loading|down` probe, not `curl -sf`, before deciding to restart
   (`grep -q 'server_state' seq-resume.sh`).
5. **`ensure` config enforcement:** assert `ensure` compares the existing
   server's `-c`/`--mem`/model against the requested values before returning 0.
6. **Arm flags survive pause/resume:** assert `seq-pause.sh` records
   `HIST_CAP/ORDER_SEED/NOCTX/TASKS` and `seq-resume.sh` re-passes them.
7. **No global pkill:** assert pause uses `RUN_PID` (and descendant PIDs) rather
   than bare `pkill -f 'bin/aider'`/`pkill -f 'run-seq\.sh'`.
8. **Restart budget persistence:** assert the budget ledger is on disk (so
   resume/relaunch does not reset it), or that the reset is explicit and tested.
9. **Dead-runner detection:** assert the loop checks `pgrep -f 'run-seq\.sh'`
   (or consumes `RESULTS`) and exits rather than churning.
10. **Clock-jump safety:** assert timing math clamps negative `age_min` and
    negative `now-last_restart`, and that the budget uses a monotonic-safe
    comparison (e.g., `CLOCK_MONOTONIC` via `date` is not available; store
    `systemd`/`/proc/uptime` ticks instead).

---

## Appendix: runtime evidence used

- `results/seq-watchdog-223309.log`: repeatedly logs `restart #10` with
  `restart budget 3/60m`; includes `tg_3s=0.08/0.01` restarts and
  `tg_3s=3.65/4.56` "healthy, waiting" — direct evidence of both the
  stale-rate false negative and the budget inconsistency.
- `results/seq-active.env`: `CTX=8192 MEM=5G`, but the live unit is
  `-c 12288` (and the rerun watchdog uses `mem=6G`) — direct evidence of
  pause/resume state mismatch (4.3). Header notes `seq-pause.sh never ran`.
- Live `journalctl -u llama-serve-p8080`: `print_timing … n_gen` increments by
  1 per line at `tg_3s≈0.01-0.03` → confirms `tg_3s` is emitted per generated
  token (no prefill signal) and that slow-but-progressing generation exists
  below the 0.5 threshold.
- `~/.local/bin/local-aider:58,62`: gates `ensure` on `curl -sf` (503 = fail)
  and passes ctx/mem but never verifies the resulting server's config.
- `bash 5.1.16`: empty-array prune under `set -u` works here (portability-only
  concern).
- No persisted restart ledger under `results/` (budget resets per process).
