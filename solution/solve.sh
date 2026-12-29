#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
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
