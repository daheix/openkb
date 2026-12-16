#!/usr/bin/env bash
# openkb-lint.sh —— OpenKB 知识库健康检查
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${OPENKB_ROOT:-$HOME/wsc/knowledge-base}"
export PGPASSWORD="${PGPASSWORD:-hindsight}"
export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-hindsight}"
export PGDATABASE="${PGDATABASE:-openkb}"
export PSQL="${PSQL:-/home/wsc/.pg0/installation/18.7.0/bin/psql}"
export PATH="/home/wsc/.pg0/installation/18.7.0/bin:$PATH"

WIKI_DIR="$ROOT_DIR/wiki"
ISSUES=0

echo "=== OpenKB 知识库健康检查 ==="

# 1. 检查 wiki 页面 frontmatter
echo ""
echo "[1/3] 检查 wiki 页面 frontmatter..."
for f in "$WIKI_DIR"/**/*.md; do
  [ -f "$f" ] || continue
  if ! head -1 "$f" | grep -q '^---$'; then
    echo "  [WARN] 缺少 frontmatter: $f"
    ISSUES=$((ISSUES + 1))
    continue
  fi
  for field in type title; do
    if ! grep -q "^${field}:" "$f" 2>/dev/null; then
      echo "  [WARN] 缺少字段 ${field}: $f"
      ISSUES=$((ISSUES + 1))
    fi
  done
done

# 2. 检查 wiki 页面之间的引用是否存在
echo ""
echo "[2/3] 检查 wiki 页面内部引用（[[...]]）..."
for f in "$WIKI_DIR"/**/*.md; do
  [ -f "$f" ] || continue
  while IFS= read -r ref; do
    [ -z "$ref" ] && continue
    target="${ref#[\[\[]}"
    target="${target%\]\]}"
    target_file="$WIKI_DIR/${target}.md"
    if [ ! -f "$target_file" ]; then
      found=$(find "$WIKI_DIR" -name "${target}.md" 2>/dev/null | head -1)
      if [ -z "$found" ]; then
        echo "  [WARN] 断链: $f -> [[${target}]] (文件不存在)"
        ISSUES=$((ISSUES + 1))
      fi
    fi
  done < <(grep -oP '\[\[[^\]]+\]\]' "$f" 2>/dev/null || true)
done

# 3. 检查索引一致性
echo ""
echo "[3/3] 检查索引一致性..."
wiki_count=$(find "$WIKI_DIR" -name "*.md" | wc -l)
# 注意：ingest 写入 kb_raw_index（kb_pages 表无写入流），一致性口径与 ingest 对齐
db_count=$(PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -t -A -c "SELECT count(*) FROM kb_raw_index WHERE file_path LIKE '${ROOT_DIR}/wiki%';" 2>/dev/null || true)
# 容错：查询失败/输出为空时兜底为 0（表可能尚未创建），保证下方整数比较不炸
db_count="${db_count//[!0-9]/}"
db_count="${db_count:-0}"
echo "  wiki 页面数: $wiki_count"
echo "  数据库页面数: $db_count"

if [ "$wiki_count" -ne "$db_count" ]; then
  echo "  [WARN] wiki 文件数与数据库记录数不一致，请运行 openkb ingest 同步"
  ISSUES=$((ISSUES + 1))
fi

echo ""
echo "=== 检查完成：发现 $ISSUES 个问题 ==="
if [ "$ISSUES" -gt 0 ]; then
  exit 1
fi
exit 0