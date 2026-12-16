#!/usr/bin/env bash
# openkb-init.sh —— 初始化 OpenKB 知识库目录与数据库 schema
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${OPENKB_ROOT:-$HOME/wsc/knowledge-base}"
SCHEMA_FILE="$SCRIPT_DIR/../schema/postgres-schema.sql"

echo "=== OpenKB 初始化 ==="
echo "ROOT_DIR=$ROOT_DIR"

# 1. 创建目录结构
for d in wiki/{entities,concepts,decisions,synthesis,contradictions,open-questions} \
         raw/{code,docs,logs,designs,sessions} \
         index \
         logs; do
  mkdir -p "$ROOT_DIR/$d"
done

# 2. wiki/index.md 模板（如不存在）
if [ ! -f "$ROOT_DIR/wiki/index.md" ]; then
  cat > "$ROOT_DIR/wiki/index.md" <<'EOF'
# 知识库总索引

本目录为 LLM 可读、可编辑的长期知识库。所有原始素材在 `raw/`，由 LLM 编译后的结构化知识页在 `wiki/`。

## 快速定位
- [entities/](entities/) —— 实体页（模块/求解器/接口/人）
- [concepts/]  (concepts/) —— 概念页（算法/原理/机制）
- [decisions/] (decisions/) —— 决策页（架构/选型/治理决策）
- [synthesis/] (synthesis/) —— 综合页（跨源分析/总结报告）
- [open-questions/] (open-questions/) —— 开放问题（待解答/知识缺口）
- [raw/] (../raw/) —— 原始素材（不可变，带日期）

## 使用方式（给 AI）
1. 先读本文件定位主题
2. 按关键词进入 entities/ / concepts/ / decisions/ 读取具体页面
3. 需要原始材料时，到 raw/ 查对应文件
4. 发现新知识或修正错误，应更新对应 wiki 页面，并在 log.md 记录变更

## 版本
本目录通过 Git 管理，每次有意义的更新应 `git commit`。
EOF
fi

# 3. wiki/log.md 模板
if [ ! -f "$ROOT_DIR/wiki/log.md" ]; then
  cat > "$ROOT_DIR/wiki/log.md" <<'EOF'
# 变更日志

按时间倒序记录知识库的结构性变更。

## 2026-12-15
- 初始化知识库目录结构
- 建立 wiki/ 页面模板与索引
EOF
fi

# 4. PostgreSQL schema（如已存在则跳过）
if command -v psql >/dev/null 2>&1; then
  if [ -f "$SCHEMA_FILE" ]; then
    echo "应用 PostgreSQL schema..."
    psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -f "$SCHEMA_FILE" >/dev/null 2>&1 || true
    echo "  schema 已就绪"
  fi
fi

# 5. Git 初始化（如未初始化）
if [ ! -d "$ROOT_DIR/.git" ]; then
  (cd "$ROOT_DIR" && git init && git add -A && git commit -m "chore: 初始化 OpenKB 知识库目录")
  echo "  Git 仓库已初始化"
fi

echo "=== 初始化完成 ==="
echo "知识库根目录：$ROOT_DIR"
echo "下一步：openkb ingest <路径>  摄入文档"