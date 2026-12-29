#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ -f workspace/app/queries/stock_position_query.rb ]; then
  echo "alternative implementation already applied"
  exit 0
fi
if git apply --check solution/alt_impl/alt_impl.patch 2>/dev/null; then
  git apply solution/alt_impl/alt_impl.patch
else
  patch -p1 < solution/alt_impl/alt_impl.patch
fi
echo "alternative implementation applied"
