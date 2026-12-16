#!/usr/bin/env bash
# openkb-query.sh —— OpenCB 知识库检索
# 用法：
#   openkb query <关键词>                    关键词全文检索（FTS）
#   openkb query --vec <文本>               向量语义检索
#   openkb query --graph <实体>             图谱遍历（A->B->C）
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

CMD1="${1:-}"
shift || true
CMD2="${1:-}"
shift || true

cmd_fulltext() {
  local q="$1"
  # 转义单引号
  local q_esc
  q_esc=$(echo "$q" | sed "s/'/''/g")
  # 项目隔离：OPENKB_PROJECT 非空时按 project 过滤（铁律 20 项目边界）
  local proj=""
  [ -n "${OPENKB_PROJECT:-}" ] && proj="project='${OPENKB_PROJECT}' AND "
  local result
  result=$(PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -t -A -F'|' -c "
    SELECT file_path, file_type, title,
           ts_rank_cd(to_tsvector('simple', coalesce(content,'') || ' ' || coalesce(title,'')), plainto_tsquery('simple', '$q_esc')) AS rank
    FROM kb_raw_index
    WHERE $proj to_tsvector('simple', coalesce(content,'') || ' ' || coalesce(title,'')) @@ plainto_tsquery('simple', '$q_esc')
    ORDER BY rank DESC
    LIMIT 10;
" 2>/dev/null)
  if [ -n "$result" ]; then
    printf '%s\n' "$result"
    return 0
  fi
  # 中文短语兜底：simple 分词器不切中文，FTS 整句无命中时改 ILIKE 子串匹配
  # 注意 AND 优先于 OR：project 过滤必须用括号包住 OR 组，否则 title 分支绕过隔离
  PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -t -A -F'|' -c "
    SELECT file_path, file_type, title, 1.0 AS rank
    FROM kb_raw_index
    WHERE $proj (content ILIKE '%$q_esc%' OR title ILIKE '%$q_esc%')
    ORDER BY file_path
    LIMIT 10;
" 2>&1
}

cmd_vector() {
  local q="$1"
  # 先向量化查询文本
  local vec_json
  vec_json=$(python3 "$SCRIPT_DIR/openkb-embed.py" --texts "$q" 2>/dev/null | tail -1)
  [ -z "$vec_json" ] && echo "向量化失败" >&2 && return 1
  local vec_str
  vec_str=$(echo "$vec_json" | python3 -c "import sys,json; print(','.join(str(x) for x in json.load(sys.stdin)['vector']))" 2>/dev/null)
  [ -z "$vec_str" ] && echo "向量解析失败" >&2 && return 1
  local proj=""
  [ -n "${OPENKB_PROJECT:-}" ] && proj="WHERE project='${OPENKB_PROJECT}'"
  PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -c "
    SELECT source_path, source_type, chunk_text,
           1 - (embedding <=> '[$vec_str]'::vector) AS similarity
    FROM kb_embeddings
    $proj
    ORDER BY embedding <=> '[$vec_str]'::vector
    LIMIT 10;
" 2>&1
}

cmd_graph() {
  local entity="$1"
  PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -c "
    WITH RECURSIVE graph_traversal(subject, predicate, object, depth) AS (
      SELECT subject, predicate, object, 1 FROM kb_graph WHERE subject = '$entity'
      UNION ALL
      SELECT g.subject, g.predicate, g.object, gt.depth + 1
      FROM kb_graph g
      JOIN graph_traversal gt ON g.subject = gt.object
      WHERE gt.depth < 3
    )
    SELECT subject, predicate, object, depth FROM graph_traversal ORDER BY depth, subject, predicate;
" 2>&1
}

case "$CMD1" in
  "")
    echo "用法：openkb query <关键词> | --vec <文本> | --graph <实体>"
    ;;
  --vec)
    [ -z "${CMD2:-}" ] && { echo "缺少查询文本" >&2; exit 1; }
    cmd_vector "$CMD2"
    ;;
  --graph)
    [ -z "${CMD2:-}" ] && { echo "缺少实体名" >&2; exit 1; }
    cmd_graph "$CMD2"
    ;;
  *)
    cmd_fulltext "$CMD1"
    ;;
esac