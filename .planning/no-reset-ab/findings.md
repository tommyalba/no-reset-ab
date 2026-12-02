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

(pending)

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
