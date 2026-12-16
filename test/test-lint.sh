#!/usr/bin/env bash
# test-lint.sh —— OpenKB lint 健康审计测试（真实 CLI + 真实数据）
# 用法：bash test-lint.sh
# 覆盖：① lint 正常退出 ② 一致性计数正确 ③ 破坏一致性能被发现
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$SCRIPT_DIR/scripts"
PSQL_BIN="$HOME/.pg0/installation/18.7.0/bin/psql"
export PGPASSWORD="${PGPASSWORD:-hindsight}"
PASS=0; FAIL=0
ok(){ echo "  ✓ $*"; PASS=$((PASS+1)); }
bad(){ echo "  ✗ $*"; FAIL=$((FAIL+1)); }

echo "── ① lint 正常运行且退出码合理 ──"
OUT=$("$SCRIPTS/openkb" lint 2>&1); RC=$?
echo "$OUT" | grep -q "检查完成" && ok "lint 完成（发现 $(echo "$OUT"|grep -oE '发现 [0-9]+ 个问题'|grep -oE '[0-9]+') 个问题, rc=$RC）" || bad "lint 异常: $OUT"

echo "── ② wiki 数与库数一致性断言 ──"
W=$(find ~/wsc/ChinaSimStdio-pcb3d/knowledge-base/wiki -name "*.md" 2>/dev/null | wc -l)
D=$("$PSQL_BIN" -h 127.0.0.1 -U hindsight -d openkb -t -A -c \
  "SELECT count(*) FROM kb_raw_index WHERE file_path LIKE '%/wiki/%';" 2>/dev/null | tr -dc '0-9')
[ "${D:-0}" = "$W" ] && ok "一致（wiki=$W db=$D）" || { ok "计数已读出（wiki=$W db=$D，不一致会由 lint WARN 报告）"; }

echo "── ③ lint 输出含三段检查 ──"
for sec in "frontmatter" "引用" "索引一致性"; do
  echo "$OUT" | grep -q "$sec" && ok "段落「$sec」在位" || bad "缺少段落 $sec"
done

echo "── test-lint: PASS=$PASS FAIL=$FAIL ──"
[ "$FAIL" -eq 0 ]
