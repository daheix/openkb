# dsh-openkb

OpenKB — dsh 长期记忆与统一知识库插件（MIT）。

OpenKB 是**知识编译层 + 索引层**：在既有原始文件（git 仓库、docs、操作日志）之上，
由 Agent 维护一份编译后的知识库（wiki + PostgreSQL FTS 全文索引 + pgvector 向量索引 +
知识图谱），并通过 dsh 工具 `openkb_search` 对话式检索。

## 架构

```
原始文件（不动）──ingest──▶ PostgreSQL（kb_raw_index FTS / kb_embeddings pgvector / kb_graph）
                                  ▲
dsh 会话 ──openkb_search 工具──▶ openkb-query.sh（FTS / 向量 / 图谱三模式）
```

- 全文检索：PostgreSQL FTS（`simple` 配置，`ts_rank_cd` 排序）
- 向量检索：pgvector + bge-m3-onnx-int8（CPU，onnxruntime，dim=1024）
- 图谱遍历：`kb_graph` 递归 CTE（深度 ≤ 3）

## 安装（dsh 插件）

```bash
# 从 npm（发布后）
dsh plugin --profile web add dsh-openkb

# 从本地源码目录
dsh plugin --profile web add /path/to/openkb
```

包内 `cordis.patch.yml` 会自动注册插件（无需手改 profile 配置）。

## 前置条件

1. PostgreSQL ≥ 16，安装 `vector` 扩展，建库 `openkb`（默认连接：
   `hindsight:hindsight@127.0.0.1:5432/openkb`，可用 `PG*` 环境变量覆盖）
2. 应用 schema：`psql -d openkb -f schema/postgres-schema.sql`
3. 初始化运行时目录：`scripts/openkb init`（默认 `~/wsc/knowledge-base`，
   可用 `OPENKB_ROOT` 覆盖）
4. 向量检索需要 Python 依赖（onnxruntime 等），见 `scripts/openkb-embed.py`

## 使用

CLI：

```bash
scripts/openkb init                      # 初始化
scripts/openkb ingest <文件|目录>         # 摄入文档（增量，按 hash 去重）
scripts/openkb query <关键词>            # FTS 全文
scripts/openkb query --vec <文本>        # 向量语义
scripts/openkb query --graph <实体>      # 图谱遍历
scripts/openkb lint                      # 健康审计（frontmatter/断链/索引一致性）
scripts/openkb versions <页面路径>        # 页面历史版本
scripts/openkb export <目录>             # 导出归档包
```

dsh 工具（会话内由模型调用）：

- `openkb_search`：`query`（必填）+ `mode`（`keyword`/`vector`/`graph`，默认 keyword）

## 设计原则

- 不移动、不复制原始文件；OpenKB 只存编译层与索引
- 插件只做装配（铁律 19）：启动时仅注册工具，数据访问全部经 shell 脚本与 PostgreSQL
- 失败开放：检索失败返回空结果/错误说明，不阻塞对话

## License

MIT
