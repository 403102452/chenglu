#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# -n is mandatory: only parse, never install/load/enable any rules.
for MODE in rules preactivation bootstrap paused wifi management; do
  /sbin/pfctl -n -a com.apple/000.chenglu -f "$ROOT/test-output/guard-fixture/$MODE.pf"
  echo "PASS PF dry-run syntax: $MODE"
done
