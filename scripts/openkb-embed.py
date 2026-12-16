#!/usr/bin/env python3
# openkb-embed.py —— OpenKB 嵌入引擎（双模式：BGE-M3 ONNX 首选 / BGE-small-zh CPU 降级）
# 用法：
#   python3 openkb-embed.py --texts "text1" "text2"   -> 打印向量 JSON
#   python3 openkb-embed.py --file FILE               -> 批量嵌入文本文件（每行一条）
#   python3 openkb-embed.py --dim                    -> 打印当前嵌入维度
# 设计：
#   优先使用本地 ONNX BGE-M3 (gpahal/bge-m3-onnx-int8)，无 GPU 即可运行；
#   若 ONNX 失败，回退 sentence-transformers BGE-small-zh (CPU)。
# 所有模型缓存位于 ~/.cache/huggingface/hub/，已预加载，不联网。
# 输出 JSON 行格式：{"text": "...", "vector": [...], "dim": N, "engine": "bge-m3-onnx"|"bge-small-zh"}
# 环境变量：OPENKB_EMBEDDING_ENGINE (force: bge-m3-onnx | bge-small-zh | auto)

import argparse
import json
import os
import sys
from pathlib import Path

PRESET_MODELS = {
    "bge-m3-onnx": {
        "local": os.path.expanduser(
            "~/.cache/huggingface/hub/models--gpahal--bge-m3-onnx-int8/snapshots/2b34e84df040034d4b9eabb62383a87c18955822"
        ),
        "dim": 1024,
    },
    "bge-small-zh": {
        "local": os.path.expanduser(
            "~/.cache/huggingface/hub/models--BAAI--bge-small-zh-v1.5/snapshots/7999e1d3359715c523056ef9478215996d62a620"
        ),
        "dim": 512,
    },
}

class EmbeddingEngine:
    def __init__(self, force_engine=None):
        self.engine = None
        self.model = None
        self.dim = None
        self._pick(force_engine)

    def _pick(self, force_engine):
        candidates = []
        if force_engine in ("bge-m3-onnx", "bge-small-zh"):
            candidates = [force_engine]
        else:
            candidates = ["bge-m3-onnx", "bge-small-zh"]
        for name in candidates:
            m = PRESET_MODELS[name]
            if Path(m["local"]).exists():
                self.engine = name
                self.local = m["local"]
                self.dim = m["dim"]
                self._load()
                return
        raise RuntimeError("no embedding model available locally")

    def _load(self):
        if self.engine == "bge-m3-onnx":
            import onnxruntime as ort
            import tokenizers
            model_path = Path(self.local) / "model_quantized.onnx"
            tok_path = Path(self.local) / "tokenizer.json"
            self.tokenizer = tokenizers.Tokenizer.from_file(str(tok_path))
            self.session = ort.InferenceSession(
                str(model_path),
                providers=["CPUExecutionProvider"],
            )
        elif self.engine == "bge-small-zh":
            from sentence_transformers import SentenceTransformer
            self.model = SentenceTransformer(self.local)
        else:
            raise RuntimeError(f"unknown engine {self.engine}")

    def encode(self, texts):
        if isinstance(texts, str):
            texts = [texts]
        if self.engine == "bge-m3-onnx":
            return self._encode_onnx(texts)
        else:
            return self.model.encode(texts, convert_to_numpy=True)

    def _encode_onnx(self, texts):
        # BGE-M3 ONNX: 输入 tokenized ids/attention_mask，输出 [batch, seq, hidden]
        import numpy as np
        encs = [self.tokenizer.encode(t) for t in texts]
        # 变长序列需 padding 到 batch 内最大长度（否则 np.array 报 inhomogeneous shape）
        max_len = max((len(e.ids) for e in encs), default=1)
        pad_id = 0
        input_ids = np.array(
            [list(e.ids) + [pad_id] * (max_len - len(e.ids)) for e in encs],
            dtype=np.int64,
        )
        attention_mask = np.array(
            [list(e.attention_mask) + [0] * (max_len - len(e.attention_mask)) for e in encs],
            dtype=np.int64,
        )
        onnx_inputs = {
            "input_ids": input_ids,
            "attention_mask": attention_mask,
        }
        # BGE-M3 ONNX 只需要 input_ids 和 attention_mask，不需要 token_type_ids

        outputs = self.session.run(None, onnx_inputs)
        # BGE-M3 ONNX 输出三元组 [dense_vecs, sparse_vecs, colbert_vecs]；
        # dense_vecs 已经是 [batch, 1024]（模型内部已完成 pooling + 归一化），直接用。
        dense = outputs[0]
        if dense.ndim == 3:
            # 兼容少数未 pooling 的导出：手工 mean pooling
            maskf = attention_mask.astype(np.float32)
            dense = (dense * maskf[:, :, None]).sum(axis=1) / maskf.sum(axis=1, keepdims=True).clip(min=1e-9)
        # L2 归一化（幂等，确保 pgvector 余弦距离正确）
        norms = np.linalg.norm(dense, axis=1, keepdims=True).clip(min=1e-9)
        return (dense / norms).astype(np.float32)


def main():
    ap = argparse.ArgumentParser(description="OpenKB 嵌入引擎")
    ap.add_argument("--texts", nargs="*", help="文本列表")
    ap.add_argument("--file", help="文本文件路径，每行一条")
    ap.add_argument("--dim", action="store_true", help="仅输出当前维度")
    ap.add_argument("--engine", choices=["bge-m3-onnx", "bge-small-zh", "auto"], default="auto",
                    help="指定引擎（auto: 自动探测）")
    args = ap.parse_args()

    eng = EmbeddingEngine(force_engine=args.engine)

    if args.dim:
        print(json.dumps({"engine": eng.engine, "dim": eng.dim}, ensure_ascii=False))
        return

    texts = []
    if args.texts:
        texts.extend(args.texts)
    if args.file:
        with open(args.file, "r", encoding="utf-8") as f:
            texts.extend([l.rstrip("\n") for l in f if l.strip()])

    if not texts:
        ap.error("需要 --texts 或 --file 指定输入")

    vecs = eng.encode(texts)
    for t, v in zip(texts, vecs):
        print(json.dumps({
            "text": t,
            "vector": v.tolist(),
            "dim": eng.dim,
            "engine": eng.engine,
        }, ensure_ascii=False))


if __name__ == "__main__":
    main()