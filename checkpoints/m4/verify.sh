#!/bin/sh
# Milestone m4 checkpoint verification. Output is redirected to a
# temporary file and every exit code is checked explicitly.
set -u
export PYTHONDONTWRITEBYTECODE=1
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT" || exit 1
TMPDIR_WORK=$(mktemp -d)
trap 'rm -rf "$TMPDIR_WORK"' EXIT INT TERM
unset REQUIRE_LIVE_INFRA
ruby "tests/test_live_integration.rb" > "$TMPDIR_WORK/test_live_integration.out" 2>&1
code=$?
cat "$TMPDIR_WORK/test_live_integration.out"
if [ "$code" -ne 0 ]; then
  exit 1
fi
ruby "tests/test_compliance.rb" > "$TMPDIR_WORK/test_compliance.out" 2>&1
code=$?
cat "$TMPDIR_WORK/test_compliance.out"
if [ "$code" -ne 0 ]; then
  exit 1
fi
python3 -B eval_logs/spdx_scan.py --out-dir "$TMPDIR_WORK/spdx" > "$TMPDIR_WORK/spdx.out" 2>&1
code=$?
cat "$TMPDIR_WORK/spdx.out"
if [ "$code" -ne 0 ]; then
  exit 1
fi
echo "checkpoint m4 passed"
exit 0
