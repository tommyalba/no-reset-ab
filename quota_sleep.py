#!/usr/bin/env python3
"""quota_sleep.py — recommend the inter-round sleep for smoke/grind loops.

Inspects the newest agent log for a run and distinguishes DAILY quota
exhaustion (Groq RPD: "requests per day") from rolling windows
(TPM/RPM: "tokens/requests per minute"), honoring the provider's own
"Please try again in <dur>" hint plus a safety margin.

Usage: quota_sleep.py <history_dir> [default_s]
  history_dir: the run's seq-work dir; its basename is the RUN_ID used
  in agent-*-seq-<RUN_ID>.log filenames under fixtures/tasks/*/.

Prints sleep seconds to stdout; reason to stderr. Always exits 0 —
a missing/stale log falls back to default_s so callers never wedge.

Env:
  QUOTA_LOG_MAX_AGE_S  ignore logs older than this (default 6h)
  QUOTA_SLEEP_MAX_S    cap on returned sleep (default 4h)
"""
import glob
import os
import re
import sys
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
TASKS_DIR = os.path.join(ROOT, "fixtures", "tasks")
MAX_LOG_AGE_S = int(os.environ.get("QUOTA_LOG_MAX_AGE_S", 6 * 3600))
SLEEP_MAX_S = int(os.environ.get("QUOTA_SLEEP_MAX_S", 4 * 3600))
TAIL_BYTES = 512 * 1024

# Groq/litellm shapes (observed 2026-12-23):
#   on requests per day (RPD): Limit 100, Used 100, Requested 1. Please try again in 14m24s.
#   on tokens per minute (TPM): Limit 8000, Used 6029, Requested 4058. Please try again in 15.6525s.
WINDOW_RE = re.compile(
    r"on (requests per day \(RPD\)|tokens per minute \(TPM\)"
    r"|requests per minute \(RPM\))((?:(?!on (?:requests|tokens) per).){0,400}?)"
    r"try again in ([0-9hms.]+)",
    re.S | re.I,
)
DAILY_RE = re.compile(r"requests per day|\bRPD\b|per day", re.I)
MINUTE_RE = re.compile(r"tokens per minute|requests per minute|\bTPM\b|\bRPM\b", re.I)


def parse_dur(s):
    """'14m24s' / '15.6525s' / '1h2m3.5s' -> seconds."""
    total = 0.0
    for num, unit in re.findall(r"([0-9.]+)\s*([hms])", s):
        total += float(num) * {"h": 3600.0, "m": 60.0, "s": 1.0}[unit]
    return total


def tail_text(path, nbytes=TAIL_BYTES):
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        if size > nbytes:
            f.seek(size - nbytes)
        data = f.read()
    return data.decode("utf-8", "replace")


def recommend(hist_dir, default_s, tasks_dir=TASKS_DIR):
    """Return (sleep_s, reason). Pure-ish: all inputs injectable for tests."""
    run_id = os.path.basename(os.path.normpath(hist_dir)) or "unknown"
    pattern = os.path.join(tasks_dir, "*", "agent-*-seq-%s.log" % run_id)
    logs = [p for p in glob.glob(pattern) if os.path.isfile(p)]
    if not logs:
        return default_s, "no agent logs for run_id=%s" % run_id
    log = max(logs, key=os.path.getmtime)
    age = time.time() - os.path.getmtime(log)
    if age > MAX_LOG_AGE_S:
        return default_s, "newest log %.0fs old (> %ds), ignoring" % (age, MAX_LOG_AGE_S)

    # Whitespace-normalize: litellm wraps long messages across lines.
    text = re.sub(r"\s+", " ", tail_text(log))
    matches = list(WINDOW_RE.finditer(text))
    if not matches:
        return default_s, "no rate-limit window in %s" % os.path.basename(log)

    m = matches[-1]  # freshest quota state wins
    window, dur_s = m.group(1), parse_dur(m.group(3))
    if DAILY_RE.search(window):
        base = dur_s if dur_s > 0 else 3600.0
        sleep_s = int(base) + 300
        reason = "RPD exhausted, provider retry-in %.0fs -> +300s margin" % base
    else:
        base = dur_s if dur_s > 0 else 60.0
        sleep_s = max(120, int(base) + 60)
        reason = "%s window, provider retry-in %.1fs -> +60s margin" % (window, base)
    return min(sleep_s, SLEEP_MAX_S), reason


def main(argv):
    hist_dir = argv[1] if len(argv) > 1 else ""
    default_s = int(argv[2]) if len(argv) > 2 else 600
    tasks_dir = os.environ.get("QUOTA_TASKS_DIR", TASKS_DIR)
    sleep_s, reason = recommend(hist_dir, default_s, tasks_dir)
    print("quota_sleep: %s (sleep=%ds)" % (reason, sleep_s), file=sys.stderr)
    print(sleep_s)


if __name__ == "__main__":
    main(sys.argv)
