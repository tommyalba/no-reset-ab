# Progress — No Reset A/B

- 2026-12-02: plan created; fixture suite + runner next.

- 18:16 — full 48-cell run launched (nohup, results/full-run.log).
  groq ~10-30s/cell; local ~7min/cell. ETA ~3h. Bug found+fixed: aider
  edited fixture inputs via repo-root resolution; work dirs now git init'd.

- 2026-12-02: all cells finished; analysis written to findings.md;
  agent-context.sh default flipped to wake-only injection.

- 2026-12-02: phase 6 launched — seq-local + seq-groq persistent arms.

- 2026-12-02: seq bug found+fixed; duplicate local runs collided on
  work-seq dirs (killed both, relaunched single clean run 243525).
  groq persistent reconstructed: TPM ceiling ~task 6, tail 1/9.

- 2026-12-02 ~00:00: local persistent at t10/10 pass; wall 399->2947s
  (~24x by pos 10, cliff at pos 6 = same point groq hit TPM ceiling).
  t11/t12 running. Trace review clean through t10. Paper scoped as
  workshop paper pending summarization arm + harder tasks.

- 2026-12-03: OOM killed t12 + Desktop; llama-server root cause fixed
  (local-aider now routes via llama-serve ensure, MemoryMax=5G,
  commit 1cdccaa6). t12 resumed via --restore-chat-history: PASS in
  594s, check.py clean, seq run COMPLETE 12/12 pass.
- 2026-12-03: agent-audit tool built (~/.local/bin/agent-audit):
  cross-family audit (groq audits local/devin output), evidence packet
  = task+diff+check+trajectory tail, severity-graded JSON verdict ->
  trajectories/audit_runs.jsonl. Smoke tests: pass-with-minor-finding
  on real impl, correct edge-case catch (range_sum start>end).
  Parser hardened for aider's whitespace-wrapped JSON output.
- Calibration TODO: run agent-audit over labeled A/B cells (known
  pass/fail) to measure false-positive rate before gating.

- 2026-12-03: agent-audit calibration run: 24 cells (12 pass work-seq,
  12 stub-fail clones), groq auditor. 23/24; sole FP = t02 confabulated
  missing-functions claim @0.99 (model limit). Packet v2 added
  full-content+before-change+check-exit-code. --check/--auditor router
  added. Gemini rate-limited; local-auditor cross-check running.

- 2026-12-04: Desktop OOM/reload killed local audit + wiped /tmp stubs
  (recreatable). Rerun: local auditor ctx-overflowed (8227>8192) because
  agent-context injected wake cache into AUDITOR calls — fixed:
  agent-audit now sets AGENT_NO_CONTEXT=1 (auditor independence bonus).
  Local Qwen3.5-4B verdict on t02: PASS@1.0 — groq FP is model-specific.
  Calibration closed: groq 23/24, local cross-check clean.

- 2026-12-04: partial-fail calibration: 6/6 caught incl stealth bsearch
  bug invisible to check.py — auditor adds real value beyond graders.
  Fixed cloud-aider 9ROUTER_* bad-substitution (router+failover dead),
  agent-audit binary-packet crash. AGENT_NO_CONTEXT=1 on auditor calls.

- 2026-12-04: agy peer review completed (results/agy-peer-review.log)
  verdict=flawed. Key verified corrections in findings.md ERRATA:
  groq tail 2/9 not 1/9; local token plateau 7.0k = aider silent
  summarization already active; groq wake wall=TPM backoff; position
  confounded with task; ceiling effect. Phase 7 scope expands:
  runner hardening + harder suite + counterbalancing are now
  prerequisites, not optional.

- 2026-12-05: OOM reboot killed nothing — all arms had already
  checkpointed. harness-eval local arm found COMPLETE on inspection
  (19/19 records): local 16/19 pass, 0 api_error. Groq arm re-read:
  7/19 headline = 12 api_error TPM artifacts; 7/7 completed cells
  passed, zero real failures. t15-csvparse = only divergence cell.
- 2026-12-05: HarnessTax telemetry added — run-ab.sh error_kind field
  (rate_limit|ctx_overflow|server|conn_or_badreq); harness-eval
  summary rows now carry tokens_sent/recv, wall_s_total, api_errors,
  error_kinds. First data: local 117.3k tok/10.3ks wall vs groq
  45.1k tok/1.8ks wall + 12 quota fails.
- 2026-12-05: repo made PUBLIC; README rewritten with findings
  section (blog-post magnitude). .aider* artifacts untracked +
  purged from all history via git filter-repo (verified 0 objects
  in fresh clone). 12 seq-work chat-history.md files now tracked
  via gitignore exception.
- 2026-12-06: planning docs reconciled — all arms complete, project
  in findings-report state (no paper planned; README is the record).
- 2026-12-11: trajectory-2 (replication arm, seq-local persistent,
  ctx=20480 mem=6G) COMPLETE: 19/19 cells, 16 pass, all infra_valid.
  Wall 7.0h (avg 22min/cell — slower than traj-1's 19min, t14 alone
  took 81min). Fails: t14-ratelimit, t15-csvparse, t19-wordwrap.
  Cross-trajectory hard cells: t14+t15 fail in BOTH traj-1 and
  traj-2 -> robust capability failures, not noise. t09/t19 are
  single-trajectory noise. Survived WSL reboot at t05 (resume #1)
  and session kill at t17 (resume #2); zero data loss.
