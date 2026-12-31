#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${ALT:-0}" = "1" ]; then
  if [ -f workspace/app/queries/stock_position_query.rb ]; then
    echo "alternative implementation already applied"
    exit 0
  fi
  if git apply --check solution/alt_impl.patch 2>/dev/null; then
    git apply solution/alt_impl.patch
  else
    patch -p1 < solution/alt_impl.patch
  fi
  echo "alternative implementation applied"
  exit 0
fi
if [ -f workspace/app/services/reservation_service.rb ] && grep -q "Single owner of stock movement" workspace/app/services/reservation_service.rb; then
  echo "reference solution already applied"
  exit 0
fi
if git apply --check solution/reference.patch 2>/dev/null; then
  git apply solution/reference.patch
else
  patch -p1 < solution/reference.patch
fi
echo "reference solution applied"
