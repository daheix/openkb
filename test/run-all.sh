#!/usr/bin/env bash
# run-all.sh —— OpenKB 测试套件唯一聚合入口（铁律 14：全绿入口唯一）
# 用法：bash run-all.sh
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOTAL_PASS=0; TOTAL_FAIL=0
for t in test-init.sh test-ingest.sh test-query.sh test-lint.sh; do
  echo "════ $t ════"
  if bash "$HERE/$t"; then
    TOTAL_PASS=$((TOTAL_PASS+1)); echo "→ $t 全绿"
  else
    TOTAL_FAIL=$((TOTAL_FAIL+1)); echo "→ $t 有失败"
  fi
  echo
done
echo "════ 汇总：$TOTAL_PASS 套通过 / $TOTAL_FAIL 套失败 ════"
[ "$TOTAL_FAIL" -eq 0 ]
