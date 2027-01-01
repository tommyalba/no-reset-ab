#!/usr/bin/env bash
# seed-memory.sh — populate a scratch OptMem store for the optmem-arm eval.
#
# The m0X/m1X memory-sensitive fixtures assume these facts exist in OptMem
# (the "frozen memory" arm). Seeding a PRIVATE store via MEMORY_DIR keeps
# the fleet's real ~/.optmem/memory out of the eval (no leakage/confound).
#
# Usage:
#   ./fixtures/memory-suite/seed-memory.sh <memory-dir>
#   MEMORY_DIR=<dir> ./fixtures/memory-suite/seed-memory.sh
#
# Then run the suite with the same MEMORY_DIR exported:
#   MEMORY_DIR=<dir> ./run-seq.sh --agent groq \
#     --tasks m01-plant-token,m02-plant-rules,t02-fix-add,t04-flatten,t06-fib,t08-wordcount,t10-reverse,m08-recall-token,m09-recall-url,m10-recall-rules,m11-recall-rules2,m12-recall-combo \
#     --hist-cap 4096 --out results/seq-groq-mem-<ts>.jsonl
# M0 arm adds --no-context (skips wake injection entirely).
set -euo pipefail
DIR="${MEMORY_DIR:-${1:?usage: seed-memory.sh <memory-dir>}}"
export MEMORY_DIR="$DIR"
MEMO="$HOME/.optmem/memo"
HERE="$(cd "$(dirname "$0")" && pwd)"

mkdir -p "$DIR"
"$MEMO" init >/dev/null 2>&1 || true
while IFS= read -r line; do
    [[ -z "${line// /}" || "$line" == \#* ]] && continue
    "$MEMO" note "$line" >/dev/null 2>&1 || echo "note failed: $line" >&2
done < "${MEMORIES_FILE:-$HERE/memories.txt}"
echo "seeded $DIR:"; "$MEMO" wake | head -8
