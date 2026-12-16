#!/usr/bin/env bash
# openkb-ingest.sh —— 摄入文档到 OpenKB 知识库
# 用法：
#   openkb ingest <文件或目录>          摄入单个文件或目录下所有文件
#   openkb ingest --batch               批量摄入 pending 队列（扫描 ChinaSimStdio docs/）
#   openkb ingest --watch               监听模式（待实现）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${OPENKB_ROOT:-$HOME/wsc/knowledge-base}"
EMBED_SCRIPT="$SCRIPT_DIR/openkb-embed.py"
PSQL="${PSQL:-psql}"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-hindsight}"
PGPASSWORD="${PGPASSWORD:-hindsight}"
PGDATABASE="${PGDATABASE:-openkb}"
export PATH="/home/wsc/.pg0/installation/18.7.0/bin:$PATH"

CMD="${1:-}"
shift || true

# 计算文件哈希
file_hash() {
  sha256sum "$1" | awk '{print $1}'
}

# SQL 字符串转义（单引号翻倍）
sql_escape() {
  sed "s/'/''/g"
}

# 提取文本（支持 md/txt/csv/log；docx 需 pandoc，暂不支持）
extract_text() {
  local f="$1"
  local ext="${f##*.}"
  case "$ext" in
    md|txt|log|csv) cat "$f" ;;
    *)          cat "$f" 2>/dev/null || true ;;
  esac
}

# 检查文件是否已索引且未变更
is_cached() {
  local f="$1"
  local h=$(file_hash "$f")
  local f_esc
  f_esc=$(printf '%s' "$f" | sql_escape)
  local cnt
  cnt=$(PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -t -A \
    -c "SELECT count(*) FROM kb_raw_index WHERE file_path='$f_esc' AND file_hash='$h'" 2>/dev/null || true)
  cnt="${cnt//[!0-9]/}"
  cnt="${cnt:-0}"
  [ "$cnt" -gt 0 ]
}

# 插入原始文档索引（Python 参数化生成 SQL，避免内联转义踩坑）
insert_raw() {
  local f="$1"
  local h ftype project title
  h=$(file_hash "$f")
  ftype="${f##*.}"
  project="${OPENKB_PROJECT:-pcb3d}"
  title=$(basename "$f")
  local sql_file
  sql_file=$(mktemp)
  python3 - "$f" "$h" "$ftype" "$project" "$title" "$sql_file" <<'PYEOF'
import sys
src, h, ftype, project, title, out = sys.argv[1:7]
raw = open(src, encoding='utf-8', errors='replace').read()[:20000].replace(chr(0), '')
def q(x): return "'" + str(x).replace("'", "''") + "'"
sql = ("INSERT INTO kb_raw_index (file_path,file_type,project,title,content,file_hash,indexed_at) "
       "VALUES (" + q(src) + "," + q(ftype) + "," + q(project) + "," + q(title) + "," + q(raw) + "," + q(h) + ",now()) "
       "ON CONFLICT (file_path) DO UPDATE SET file_type=EXCLUDED.file_type,title=EXCLUDED.title,"
       "content=EXCLUDED.content,file_hash=EXCLUDED.file_hash,indexed_at=now();\n")
open(out, 'w', encoding='utf-8').write(sql)
PYEOF
  PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -f "$sql_file" >/dev/null 2>&1 || true
  rm -f "$sql_file"
  return 0
}

# 向量化并插入嵌入表（幂等：先清理该文件旧向量再重建）
embed_and_insert() {
  local f="$1"
  local f_esc
  f_esc=$(printf '%s' "$f" | sql_escape)
  # 幂等：清理旧向量，避免重复堆积
  PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
    -c "DELETE FROM kb_embeddings WHERE source_path='$f_esc';" >/dev/null 2>&1 || true
  local content
  content=$(extract_text "$f")
  # 按段落切分（空行分隔），每段作为一个向量
  local para_idx=0
  while IFS= read -r para; do
    [ -z "$para" ] && continue
    # 通过 embed 脚本获取向量
    local vec_json
    vec_json=$(python3 "$SCRIPT_DIR/openkb-embed.py" --texts "$para" 2>/dev/null | tail -1)
    [ -z "$vec_json" ] && continue
    local vec_str
    vec_str=$(echo "$vec_json" | python3 -c "import sys,json; d=json.load(sys.stdin); print(','.join(str(x) for x in d['vector']))" 2>/dev/null)
    [ -z "$vec_str" ] && continue
    local para_esc
    para_esc=$(printf '%s' "$para" | sql_escape)
    # 插入向量
    PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" <<EOF 2>/dev/null || true
INSERT INTO kb_embeddings (source_type, source_path, chunk_index, chunk_text, embedding, model, created_at)
VALUES ('raw_doc', '$f_esc', $para_idx, '$para_esc', '[$vec_str]', 'bge-m3-onnx', now());
EOF
    para_idx=$((para_idx + 1))
  done < <(echo "$content" | awk 'BEGIN{RS="";FS="\n"} {print}')
}

cmd_ingest_file() {
  local f="$1"
  [ -f "$f" ] || { echo "文件不存在: $f" >&2; return 1; }
  if is_cached "$f"; then
    echo "跳过（未变更）: $f"
    return 0
  fi
  echo "摄入: $f"
  insert_raw "$f"
  if [ "${OPENKB_NO_VEC:-0}" != "1" ]; then
    embed_and_insert "$f"
  fi
  local f_esc
  f_esc=$(printf '%s' "$f" | sql_escape)
  PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" <<EOF 2>/dev/null || true
INSERT INTO kb_ingest_log (action, target, result, detail)
VALUES ('ingest', '$f_esc', 'ok', '{"file_type":"${f##*.}"}');
EOF
  echo "  完成: $f"
  return 0
}

cmd_ingest_dir() {
  local dir="$1"
  [ -d "$dir" ] || { echo "目录不存在: $dir" >&2; return 1; }
  echo "扫描目录: $dir"
  local count=0 ok=0 fail=0 skip=0
  while IFS= read -r -d '' f; do
    count=$((count + 1))
    if is_cached "$f"; then
      skip=$((skip + 1))
      continue
    fi
    if cmd_ingest_file "$f"; then
      ok=$((ok + 1))
    else
      echo "  [WARN] 摄入失败: $f" >&2
      fail=$((fail + 1))
    fi
  done < <(find "$dir" -type f \( -name "*.md" -o -name "*.txt" -o -name "*.csv" -o -name "*.log" \) -print0 | sort -z)
  echo "目录完成，共 $count 个文件（ok=$ok skip=$skip fail=$fail）"
}

cmd_batch() {
  echo "批量扫描 ChinaSimStdio docs/ ..."
  local targets=(
    "/home/wsc/wsc/ChinaSimStdio/docs"
    "/home/wsc/wsc/ChinaSimStdio/操作记录"
    "/home/wsc/wsc/ChinaSimStdio/plans"
  )
  for t in "${targets[@]}"; do
    [ -d "$t" ] && cmd_ingest_dir "$t"
  done
  echo "批量摄入完成"
}

case "$CMD" in
  "")
    echo "用法：openkb ingest <文件|目录> | --batch | --watch"
    ;;
  --batch)
    cmd_batch
    ;;
  --watch)
    echo "watch 模式暂未实现"
    ;;
  *)
    if [ -f "$CMD" ]; then cmd_ingest_file "$CMD"
    elif [ -d "$CMD" ]; then cmd_ingest_dir "$CMD"
    else echo "未知参数: $CMD" >&2; exit 1; fi
    ;;
esac