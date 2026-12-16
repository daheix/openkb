#!/usr/bin/env bash
# openkb-versions.sh —— 查看页面版本历史
# 用法：openkb versions <页面路径>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${OPENKB_ROOT:-$HOME/wsc/knowledge-base}"
export PGPASSWORD="${PGPASSWORD:-hindsight}"
export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-hindsight}"
export PGDATABASE="${PGDATABASE:-openkb}"
export PATH="/home/wsc/.pg0/installation/18.7.0/bin:$PATH"

PAGE_ID="${1:-}"
if [ -z "$PAGE_ID" ]; then
  echo "用法：openkb versions <页面路径（如 pages/decisions/方案A-电机冷却.md）>"
  exit 1
fi

PGPASSWORD="$PGPASSWORD" psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -c "
  SELECT version, change_reason, author, created_at
  FROM kb_versions
  WHERE page_id = '$PAGE_ID'
  ORDER BY version DESC;
" 2>&1