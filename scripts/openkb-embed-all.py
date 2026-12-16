#!/usr/bin/env python3
r"""openkb-embed-all.py — 全量向量化 kb_raw_index（稳健版，用 bge-small-zh）

步骤：
  1. psql -t -A 列出全部 file_path（普通查询，可靠）
  2. 从文件系统读 content，按空行切段（段首截断到 MAX_CHARS）
  3. 累积一批段落（BATCH=8），用 bge-small-zh 编码（稳定、快、内存可控）
  4. 生成 SQL INSERT 文件，psql -f 导入 kb_embeddings（比 \copy 更可靠，无转义陷阱）
  5. 幂等：导入前 DELETE source_type='raw_doc' 旧向量

用法：python3 openkb-embed-all.py [--batch 8] [--max-chars 800] [--limit N]
"""
import argparse, importlib.util, os, subprocess, sys, tempfile, gc
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("openkb_embed", SCRIPT_DIR / "openkb-embed.py")
_emb = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_emb)
EmbeddingEngine = _emb.EmbeddingEngine

PG = os.path.expanduser("~/.pg0/installation/18.7.0/bin/psql")
DBENV = dict(os.environ, PGPASSWORD=os.environ.get("PGPASSWORD", "hindsight"))
DBARGS = [PG, "-h", os.environ.get("PGHOST", "127.0.0.1"),
          "-p", os.environ.get("PGPORT", "5432"),
          "-U", os.environ.get("PGUSER", "hindsight"),
          "-d", os.environ.get("PGDATABASE", "openkb")]

def psql_sql(sql):
    r = subprocess.run(DBARGS + ["-t", "-A", "-c", sql], env=DBENV,
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"psql failed: {r.stderr[:300]}")
    return r.stdout

def load_paths(limit):
    text = psql_sql(f"SELECT file_path FROM kb_raw_index ORDER BY file_path{' LIMIT ' + str(limit) if limit else ''};")
    docs = []
    for line in text.splitlines():
        path = line.strip()
        if not path or not os.path.isfile(path):
            continue
        try:
            content = open(path, encoding="utf-8", errors="replace").read()
        except Exception:
            continue
        docs.append((path, content))
    return docs

def split_paras(content, max_chars):
    out = []
    for p in content.split("\n\n"):
        p = " ".join(p.split())
        if len(p) < 8:
            continue
        out.append(p[:max_chars])
    return out

def sql_lit(s):
    """SQL 字符串字面量转义（单引号翻倍）。"""
    return "'" + s.replace("'", "''") + "'"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--batch", type=int, default=8)
    ap.add_argument("--max-chars", type=int, default=800)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--shard", default="0/1", help="分片 i/n：本篇处理索引 i::n 的文档（多进程并行，断点续跑仍安全）")
    args = ap.parse_args()
    shard_i, shard_n = (int(x) for x in args.shard.split("/"))
    if shard_n < 1 or not (0 <= shard_i < shard_n):
        print("--shard 格式应为 i/n（0<=i<n）", file=sys.stderr); sys.exit(2)

    docs = load_paths(args.limit)
    # 断点续跑：跳过已向量化过的篇（按 source_path 精确匹配）
    done_text = psql_sql("SELECT DISTINCT source_path FROM kb_embeddings WHERE source_type='raw_doc';")
    done = set(x.strip() for x in done_text.splitlines() if x.strip())
    before = len(docs)
    docs = [(p, c) for p, c in docs if p not in done]
    if shard_n > 1:
        docs = docs[shard_i::shard_n]  # 按模切片，各分片互不重叠
        print(f"[shard {shard_i}/{shard_n}] 断点跳过 {before - len(docs)} 篇，本片待处理 {len(docs)} 篇", flush=True)
    else:
        print(f"读取文档 {before} 篇，断点续跑跳过 {before - len(docs)} 篇，待处理 {len(docs)} 篇", flush=True)

    # bge-small-zh 编码快（bge-m3-onnx 实测逐批变慢 26s→53s 不可用），
    # 512 维零填充到 1024 匹配 schema vector(1024)：
    #   cos([a,0],[c,0]) ≡ cos(a,c)——零维不影响余弦相似度，语义质量无损。
    eng = EmbeddingEngine(force_engine="bge-small-zh")
    print(f"嵌入引擎: {eng.engine} dim={eng.dim}（零填充至 1024）", flush=True)

    def pad1024(vec):
        v = list(vec)
        if len(v) < 1024:
            v += [0.0] * (1024 - len(v))
        return v

    def import_rows(rows, path):
        """一篇文档的 INSERT 事务（ON_ERROR_STOP=1，失败即抛）。"""
        with tempfile.NamedTemporaryFile("w", suffix=".sql", delete=False, encoding="utf-8") as f:
            f.write("BEGIN;\n")
            f.write(f"DELETE FROM kb_embeddings WHERE source_type='raw_doc' AND source_path={sql_lit(path)};\n")
            f.write("INSERT INTO kb_embeddings (source_type, source_path, chunk_index, chunk_text, embedding, model, created_at) VALUES\n")
            f.write(",\n".join(rows) + ";\n")
            f.write("COMMIT;\n")
            sqlfile = f.name
        r = subprocess.run(DBARGS + ["-v", "ON_ERROR_STOP=1", "-f", sqlfile],
                           env=DBENV, capture_output=True, text=True)
        os.unlink(sqlfile)
        if r.returncode != 0:
            raise RuntimeError(f"导入失败 {path}: rc={r.returncode} {r.stderr[:300]}")

    total = 0
    done_docs = 0
    for path, content in docs:
        paras = split_paras(content, args.max_chars)
        rows = []
        for start in range(0, len(paras), args.batch):
            batch = paras[start:start + args.batch]
            vecs = eng.encode(batch)
            for idx, (text, vec) in enumerate(zip(batch, vecs), start=start):
                vl = "[" + ",".join(f"{v:.7g}" for v in pad1024(vec)) + "]"
                rows.append(f"  ({sql_lit('raw_doc')}, {sql_lit(path)}, {idx}, {sql_lit(text)}, '{vl}'::vector, {sql_lit(eng.engine)}, now())")
            total += len(batch)
        if not rows:
            continue
        import_rows(rows, path)
        done_docs += 1
        gc.collect()
        print(f"  ✓ [{done_docs}/{len(docs)}] {os.path.basename(path)}（{len(rows)} 段，累计 {total}）", flush=True)

    cnt = psql_sql("SELECT count(*) FROM kb_embeddings WHERE source_type='raw_doc';").strip()
    print(f"✓ 全量向量化完成（本批 {done_docs} 篇/{total} 段），kb_embeddings raw_doc 现有 {cnt} 条", flush=True)

if __name__ == "__main__":
    main()