#!/usr/bin/env bash
# run-all.sh — single entrypoint for the harness test trio. This is the
# "one command knows if it's right" gate: static contracts, mocked
# runner contracts, and generative property tests, in that order.
# CI (if added later) calls exactly this.
set -uo pipefail
cd "$(dirname "$0")/.."
rc=0
./tests/infra-invariants.sh || rc=1
python3 tests/runner_contracts.py   || rc=1
python3 tests/property_invariants.py || rc=1
exit $rc
