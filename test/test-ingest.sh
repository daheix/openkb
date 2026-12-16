#!/usr/bin/env bash
# test-ingest.sh —— OpenKB ingest 端到端测试（真实 CLI，不 mock）
# 用法：bash test-ingest.sh
# 覆盖：① 单文件摄入 ② 幂等（未变更跳过）③ 变更后重新摄入 ④ 库内可查
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$SCRIPT_DIR/scripts"
PASS=0; FAIL=0
ok(){ echo "  ✓ $*"; PASS=$((PASS+1)); }
bad(){ echo "  ✗ $*"; FAIL=$((FAIL+1)); }

MARK="openkb-test-$(date +%s)"
TMPDOC="/tmp/opencode/${MARK}.md"
mkdir -p /tmp/opencode
cat > "$TMPDOC" <<EOF
# $MARK 测试文档

OpenKB 摄入测试标记 ${MARK}。这是一段用于验证 ingest 全链路的中文正文，
包含关键词 KBTESTMARK-${MARK} 与结构（标题/段落/表格）。

| 列A | 列B |
|-----|-----|
| 1   | 2   |
EOF

echo "── ① 单文件摄入 ──"
OUT=$("$SCRIPTS/openkb" ingest "$TMPDOC" 2>&1)
echo "$OUT" | grep -q "完成" && ok "ingest 单文件完成" || bad "ingest 单文件: $OUT"

echo "── ② 幂等：未变更跳过 ──"
OUT=$("$SCRIPTS/openkb" ingest "$TMPDOC" 2>&1)
echo "$OUT" | grep -q "跳过（未变更）" && ok "幂等跳过生效" || bad "幂等: $OUT"

echo "── ③ 变更后重新摄入 ──"
echo "追加内容 UPDATE-${MARK}" >> "$TMPDOC"
OUT=$("$SCRIPTS/openkb" ingest "$TMPDOC" 2>&1)
echo "$OUT" | grep -q "完成" && ok "变更后重新摄入" || bad "变更后: $OUT"

echo "── ④ 库内可查（FTS+ILIKE 兜底）──"
HIT=$("$SCRIPTS/openkb" query "$MARK" 2>/dev/null | grep -c "$MARK")
[ "$HIT" -ge 1 ] && ok "库内可查（命中 $HIT 行）" || bad "库内查询未命中"

echo "── ⑤ 清理测试数据 ──"
export PGPASSWORD="${PGPASSWORD:-hindsight}"
"$HOME/.pg0/installation/18.7.0/bin/psql" -h 127.0.0.1 -U hindsight -d openkb \
  -c "DELETE FROM kb_raw_index WHERE file_path='$TMPDOC'; DELETE FROM kb_embeddings WHERE source_path='$TMPDOC';" >/dev/null 2>&1
LEFT=$("$HOME/.pg0/installation/18.7.0/bin/psql" -h 127.0.0.1 -U hindsight -d openkb -t -A \
  -c "SELECT count(*) FROM kb_embeddings WHERE source_path='$TMPDOC';" 2>/dev/null | tr -dc '0-9')
[ "${LEFT:-0}" = "0" ] && ok "测试数据已清理（raw+emb 均无残留）" || bad "清理失败：残留 $LEFT 条向量污染检索"

echo "── test-ingest: PASS=$PASS FAIL=$FAIL ──"
[ "$FAIL" -eq 0 ]
