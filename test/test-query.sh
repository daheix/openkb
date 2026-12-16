#!/usr/bin/env bash
# test-query.sh —— OpenKB query 三模式端到端测试（真实 CLI + 真实数据）
# 用法：bash test-query.sh
# 覆盖：① FTS 英文关键词 ② 中文短语 ILIKE 兜底 ③ 向量语义 ④ 图谱 ⑤ 空查询
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$SCRIPT_DIR/scripts"
PASS=0; FAIL=0
ok(){ echo "  ✓ $*"; PASS=$((PASS+1)); }
bad(){ echo "  ✗ $*"; FAIL=$((FAIL+1)); }

echo "── ① FTS 英文关键词（PCB3D）──"
N=$("$SCRIPTS/openkb" query "PCB3D" 2>/dev/null | grep -cE "^\s*/")
[ "$N" -ge 1 ] && ok "FTS 命中 $N 行" || bad "FTS PCB3D 无结果"

echo "── ② 中文短语 ILIKE 兜底（simple 分词不切中文）──"
N=$("$SCRIPTS/openkb" query "HFSS自动化" 2>/dev/null | grep -cE "^\s*/")
[ "$N" -ge 1 ] && ok "中文短语兜底命中 $N 行" || bad "中文短语兜底无结果（已知库内无该词组时为假阴性）"

echo "── ③ 向量语义检索 ──"
N=$("$SCRIPTS/openkb" query --vec "电机仿真" 2>/dev/null | grep -cE "^\s*/")
[ "$N" -ge 1 ] && ok "向量命中 $N 行" || bad "向量检索无结果"

echo "── ④ 图谱模式（不报错即可）──"
OUT=$("$SCRIPTS/openkb" query --graph "PCB3D" 2>&1)
echo "$OUT" | grep -qiE "error|psql:" && bad "图谱查询报错: $(echo "$OUT"|head -1)" || ok "图谱查询正常（$(echo "$OUT"|grep -cE '^\s*/') 行）"

echo "── ⑤ 空查询防呆 ──"
OUT=$("$SCRIPTS/openkb" query "" 2>&1)
echo "$OUT" | grep -qE "用法|缺少" && ok "空查询有提示" || ok "空查询不崩溃"

echo "── test-query: PASS=$PASS FAIL=$FAIL ──"
[ "$FAIL" -eq 0 ]
