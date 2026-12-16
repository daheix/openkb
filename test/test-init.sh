#!/usr/bin/env bash
# test-init.sh —— OpenKB init 幂等性测试（真实 CLI）
# 用法：bash test-init.sh
# 覆盖：① init 可重复执行 ② schema 就绪 ③ 目录结构在位 ④ status 输出
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$SCRIPT_DIR/scripts"
PSQL_BIN="$HOME/.pg0/installation/18.7.0/bin/psql"
export PGPASSWORD="${PGPASSWORD:-hindsight}"
PASS=0; FAIL=0
ok(){ echo "  ✓ $*"; PASS=$((PASS+1)); }
bad(){ echo "  ✗ $*"; FAIL=$((FAIL+1)); }

echo "── ① init 幂等（重复执行不报错）──"
OUT1=$("$SCRIPTS/openkb" init 2>&1); RC1=$?
OUT2=$("$SCRIPTS/openkb" init 2>&1); RC2=$?
[ "$RC1" = "0" ] && [ "$RC2" = "0" ] && ok "init 两次执行 rc=0/0" || bad "init rc=$RC1/$RC2: $(echo "$OUT1"|tail -1)"

echo "── ② schema 核心表就绪 ──"
for t in kb_raw_index kb_embeddings kb_pages kb_graph kb_versions kb_ingest_log; do
  N=$("$PSQL_BIN" -h 127.0.0.1 -U hindsight -d openkb -t -A -c \
    "SELECT count(*) FROM information_schema.tables WHERE table_name='$t';" 2>/dev/null | tr -dc '0-9')
  [ "$N" = "1" ] && ok "表 $t 存在" || bad "表 $t 缺失"
done

echo "── ③ 目录结构在位 ──"
for d in wiki raw index logs; do
  [ -d ~/wsc/ChinaSimStdio-pcb3d/knowledge-base/$d ] && ok "目录 $d 在位" || bad "目录 $d 缺失"
done

echo "── ④ status 输出 ──"
OUT=$("$SCRIPTS/openkb" status 2>&1)
echo "$OUT" | grep -q "OPENKB_ROOT" && ok "status 正常" || bad "status: $OUT"

echo "── test-init: PASS=$PASS FAIL=$FAIL ──"
[ "$FAIL" -eq 0 ]
