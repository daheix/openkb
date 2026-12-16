-- OpenKB PostgreSQL Schema (v1.0)
-- 依赖: PostgreSQL 18 + pgvector 扩展
-- 设计: 混合检索 = pgvector(稠密向量 HNSW) + PostgreSQL FTS(BM25 全文) + 标量过滤

-- ============================================================
-- 1. wiki 页面元数据表
-- ============================================================
CREATE TABLE IF NOT EXISTS kb_pages (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    page_id TEXT UNIQUE NOT NULL,          -- 'entities/方案A-电机冷却'
    page_type TEXT NOT NULL,               -- entity|concept|decision|synthesis|contradiction|open-question
    title TEXT NOT NULL,
    description TEXT,
    version INTEGER NOT NULL DEFAULT 1,
    status TEXT NOT NULL DEFAULT 'active', -- draft|active|deprecated|resolved
    source_paths TEXT[],                   -- 引用的原始文件路径
    tags TEXT[],
    created_at TIMESTAMPTZ DEFAULT now(),
    updated_at TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_pages_type ON kb_pages (page_type);
CREATE INDEX IF NOT EXISTS idx_pages_status ON kb_pages (status);
CREATE INDEX IF NOT EXISTS idx_pages_tags ON kb_pages USING GIN (tags);

-- ============================================================
-- 2. 版本历史表（每次修改记录，查询默认取最高版本）
-- ============================================================
CREATE TABLE IF NOT EXISTS kb_versions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    page_id TEXT NOT NULL,
    version INTEGER NOT NULL,
    content TEXT NOT NULL,                 -- 页面完整 Markdown
    change_reason TEXT,
    author TEXT,
    created_at TIMESTAMPTZ DEFAULT now(),
    UNIQUE (page_id, version)
);
CREATE INDEX IF NOT EXISTS idx_versions_page ON kb_versions (page_id, version DESC);

-- ============================================================
-- 3. 向量嵌入表（pgvector HNSW）
-- ============================================================
CREATE TABLE IF NOT EXISTS kb_embeddings (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    source_type TEXT NOT NULL,             -- 'wiki_page' | 'raw_doc' | 'code_symbol'
    source_path TEXT NOT NULL,
    project TEXT DEFAULT '',               -- 项目隔离：'sci' | 'pcb3d' | ''（全局）
    chunk_index INTEGER DEFAULT 0,
    chunk_text TEXT NOT NULL,
    embedding vector(1024),                -- bge-m3 dim=1024
    model TEXT DEFAULT 'bge-m3-onnx-int8',
    created_at TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_embeddings_project
    ON kb_embeddings (project);
CREATE INDEX IF NOT EXISTS idx_embeddings_vector
    ON kb_embeddings USING hnsw (embedding vector_cosine_ops);
CREATE INDEX IF NOT EXISTS idx_embeddings_source
    ON kb_embeddings (source_type, source_path);

-- ============================================================
-- 4. 原始文件索引表（docs/日志/全量文档入库）
-- ============================================================
CREATE TABLE IF NOT EXISTS kb_raw_index (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    file_path TEXT UNIQUE NOT NULL,
    file_type TEXT NOT NULL,               -- md|csv|docx|txt|log|code
    project TEXT NOT NULL DEFAULT 'ChinaSimStdio',
    title TEXT,
    content TEXT,                          -- 提取的纯文本
    file_hash TEXT,                        -- 内容哈希（增量检测）
    file_size INTEGER,
    indexed_at TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_raw_project ON kb_raw_index (project, file_type);
-- 全文检索（BM25，支持中英文）
CREATE INDEX IF NOT EXISTS idx_raw_fts
    ON kb_raw_index USING GIN (to_tsvector('simple', coalesce(content,'') || ' ' || coalesce(title,'')));

-- ============================================================
-- 5. wiki 页面全文检索（BM25）
-- ============================================================
ALTER TABLE kb_pages ADD COLUMN IF NOT EXISTS
    search_vector tsvector GENERATED ALWAYS AS (
        setweight(to_tsvector('simple', coalesce(title,'')), 'A') ||
        setweight(to_tsvector('simple', coalesce(description,'')), 'B') ||
        setweight(to_tsvector('simple', coalesce(page_id,'')), 'C')
    ) STORED;
CREATE INDEX IF NOT EXISTS idx_pages_fts
    ON kb_pages USING GIN (search_vector);

-- ============================================================
-- 6. 轻量图三元组（实体-关系-实体）
-- ============================================================
CREATE TABLE IF NOT EXISTS kb_graph (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    subject TEXT NOT NULL,                 -- 'entities/方案A-电机冷却'
    predicate TEXT NOT NULL,               -- supersedes|depends_on|uses|references|part_of|contradicts
    object TEXT NOT NULL,                  -- 'entities/方案B-电机冷却'
    metadata JSONB DEFAULT '{}',
    created_at TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_graph_subject ON kb_graph (subject);
CREATE INDEX IF NOT EXISTS idx_graph_object ON kb_graph (object);
CREATE INDEX IF NOT EXISTS idx_graph_predicate ON kb_graph (predicate);

-- ============================================================
-- 7. 冲突/候选/操作日志表
-- ============================================================
CREATE TABLE IF NOT EXISTS kb_ingest_log (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    action TEXT NOT NULL,                  -- 'scan'|'ingest'|'compile'|'lint'|'query'
    target TEXT,
    result TEXT,
    detail JSONB DEFAULT '{}',
    created_at TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_ingest_time ON kb_ingest_log (created_at DESC);