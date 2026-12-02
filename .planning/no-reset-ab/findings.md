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
