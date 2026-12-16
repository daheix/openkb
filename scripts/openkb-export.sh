#!/usr/bin/env bash
# openkb-export.sh —— 导出知识库为归档包（用于备份或在 dsh 插件市场分享）
# 用法：
#   openkb export <输出目录>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${OPENKB_ROOT:-$HOME/wsc/knowledge-base}"
export PGPASSWORD="${PGPASSWORD:-hindsight}"
export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-hindsight}"
export PGDATABASE="${PGDATABASE:-openkb}"
export PATH="/home/wsc/.pg0/installation/18.7.0/bin:$PATH"

OUT_DIR="${1:-./openkb-export-$(date +%Y%m%d)}"
mkdir -p "$OUT_DIR"

echo "=== OpenKB 导出 ==="
echo "导出目录：$OUT_DIR"

# 1. 导出 wiki 页面
echo "正在导出 wiki 页面..."
mkdir -p "$OUT_DIR/wiki"
cp -r "$ROOT_DIR/wiki/"* "$OUT_DIR/wiki/" 2>/dev/null || true

# 2. 导出 raw 索引
echo "正在导出 raw 索引..."
mkdir -p "$OUT_DIR/raw"
PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -c "\copy (SELECT * FROM kb_raw_index) TO '$OUT_DIR/raw/kb_raw_index.csv' CSV HEADER" 2>/dev/null || true

# 3. 导出嵌入向量（仅元数据，不包含向量数据，避免文件过大）
echo "正在导出嵌入元数据..."
mkdir -p "$OUT_DIR/index"
PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -c "\copy (SELECT source_type, source_path, chunk_index, chunk_text, model, created_at FROM kb_embeddings) TO '$OUT_DIR/index/kb_embeddings_meta.csv' CSV HEADER" 2>/dev/null || true

# 4. 导出图谱
echo "正在导出图谱..."
PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -c "\copy (SELECT * FROM kb_graph) TO '$OUT_DIR/index/kb_graph.csv' CSV HEADER" 2>/dev/null || true

# 5. 打包
echo "正在打包..."
tar -czf "$OUT_DIR.tar.gz" -C "$(dirname "$OUT_DIR")" "$(basename "$OUT_DIR")"
echo "导出完成：$OUT_DIR.tar.gz"
echo "大小：$(du -h "$OUT_DIR.tar.gz" | awk '{print $1}')"