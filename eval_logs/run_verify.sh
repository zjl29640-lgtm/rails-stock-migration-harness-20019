#!/usr/bin/env bash
# Reproduce every recorded check locally. Pass --docker to also
# build the solve container with docker compose.
set -u
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
STATUS=0

stage_copy() {
  mkdir -p "$WORK/$1"
  tar --exclude=.git -cf - . | (cd "$WORK/$1" && tar -xf -)
}

run_verifier() {
  # $1 stage name, $2 log file, $3 expected: fail or pass
  (cd "$WORK/$1" && ruby verifier/verify.rb) > "$WORK/$1.out" 2>&1
  code=$?
  sed -e "s|$WORK|<tmp>|g" -e "s|$ROOT|<repo>|g" "$WORK/$1.out" > "eval_logs/$2"
  tail -2 "eval_logs/$2"
  if [ "$3" = fail ] && [ "$code" -eq 0 ]; then
    echo "ERROR: $1 verifier unexpectedly passed"; STATUS=1
  fi
  if [ "$3" = pass ] && [ "$code" -ne 0 ]; then
    echo "ERROR: $1 verifier failed with exit $code"; STATUS=1
  fi
}

echo "== unmodified baseline must fail =="
stage_copy nop
run_verifier nop unmodified_fail.txt fail

echo "== reference solution must pass =="
stage_copy reference
(cd "$WORK/reference" && bash solution/solve.sh)
run_verifier reference patched_pass.txt pass

echo "== alternative implementation must pass =="
stage_copy alt
(cd "$WORK/alt" && bash solution/alt_impl/apply_alt_impl.sh)
run_verifier alt alt_impl_pass.txt pass

echo "== negative controls must be rejected =="
python3 eval_logs/negative_controls.py > "$WORK/negative.out" 2>&1
code=$?
sed -e "s|$WORK|<tmp>|g" -e "s|$ROOT|<repo>|g" "$WORK/negative.out" > eval_logs/negative_suite.txt
cat eval_logs/negative_suite.txt
[ "$code" -ne 0 ] && STATUS=1

echo "== SPDX and dependency scan =="
python3 eval_logs/spdx_scan.py
[ "$?" -ne 0 ] && STATUS=1

if [ "${1:-}" = "--docker" ]; then
  echo "== docker compose build =="
  docker compose build --no-cache || STATUS=1
else
  echo "docker build not run here; rerun with --docker where a daemon is available"
fi

if [ -f SHA256SUMS ]; then
  echo "== checksum manifest =="
  sha256sum -c SHA256SUMS || STATUS=1
fi

if [ "$STATUS" -eq 0 ]; then
  echo "run_verify: all checks passed"
else
  echo "run_verify: FAILURES present"
fi
exit "$STATUS"
