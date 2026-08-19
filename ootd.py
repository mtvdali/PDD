#!/usr/bin/env python3
"""
OOTD — 来图索图 · 图片索引与反向搜图工具
============================================
用法:
  python3 ootd.py download    [--url URL] [--size thumb|medium|large]
  python3 ootd.py index       [--dir DIR]
  python3 ootd.py search      [--query IMAGE] [--topk 24]
  python3 ootd.py clip-index  [--limit N] [--batch-size B]
  python3 ootd.py clip-search [--query IMAGE] [--topk 24]
  python3 ootd.py status

开源库依赖链:
  imagehash — 感知哈希 (pHash/dHash/wHash)  [pip install imagehash]
  Pillow    — 图片读写与缩略图生成         [pip install Pillow]
  numpy     — 向量相似度计算                [pip install numpy]
  opencv    — 颜色直方图 + 边缘检测 (可选)  [pip install opencv-python]
  sqlite3   — 内置，元数据 + FTS5 搜索
  playwright — 无头浏览器 (Yupoo JS 渲染)  [pip install playwright]
  以上纯 CPU，macOS 原生开箱即用，无需 GPU / 模型下载。

数据库: ~/Library/Application Support/OOTD/images.db
图片库: ~/Pictures/Yupoo

2026-06-27
"""

import os, sys, re, json, time, hashlib, sqlite3, argparse
from pathlib import Path
from urllib.parse import urlparse

# ── 路径常量 ──────────────────────────────────────────────
APP_NAME   = "OOTD"
BASE_DIR   = Path.home() / "Pictures"  / "Yupoo"
DB_DIR     = Path.home() / "Library"   / "Application Support" / APP_NAME
DB_PATH    = DB_DIR / "images.db"
THUMB_DIR  = Path.home() / "Library"   / "Caches" / APP_NAME / "thumbs"
CLIP_INDEX_PATH = DB_DIR / "clip.faiss"
CLIP_CACHE_DIR  = Path.home() / ".cache" / "image_search_model"
CLIP_MODEL_NAME = "Qdrant/clip-ViT-B-32-vision"

# Playwright ARM64 修复：headless_shell SEGV → 用全功能 Chromium
_CHROMIUM_HEADLESS_SHELL = (
    Path.home() / "Library/Caches/ms-playwright/"
    "chromium_headless_shell-1223/chrome-headless-shell-mac-arm64/chrome-headless-shell"
)
_CHROMIUM_FULL = (
    Path.home() / "Library/Caches/ms-playwright/"
    "chromium-1223/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
)

# ── 第三方依赖懒加载 ──────────────────────────────────────
_PIL_IMAGE = None
_IMAGEHASH = None
_NP        = None
_CV2       = None
_CLIP_MODEL = None

def _ensure_pil():
    global _PIL_IMAGE
    if _PIL_IMAGE is None:
        from PIL import Image as _Img
        _PIL_IMAGE = _Img
    return _PIL_IMAGE

def _ensure_imagehash():
    global _IMAGEHASH
    if _IMAGEHASH is None:
        import imagehash as _ih
        _IMAGEHASH = _ih
    return _IMAGEHASH

def _ensure_np():
    global _NP
    if _NP is None:
        import numpy as _np
        _NP = _np
    return _NP

def _ensure_cv2():
    global _CV2
    if _CV2 is None:
        import cv2 as _cv
        _CV2 = _cv
    return _CV2

def _ensure_clip():
    global _CLIP_MODEL
    if _CLIP_MODEL is None:
        from fastembed import ImageEmbedding
        # 最优 Mac 硬件加速：M3 为 4 性能核，onnxruntime 实测 threads=4 最快
        # （threads=8 反而慢 20%，threads=1 慢 4 倍）
        _CLIP_MODEL = ImageEmbedding(
            CLIP_MODEL_NAME,
            cache_dir=str(CLIP_CACHE_DIR),
            threads=4,
        )
    return _CLIP_MODEL

# ── 数据库层 ───────────────────────────────────────────────

def get_db() -> sqlite3.Connection:
    DB_DIR.mkdir(parents=True, exist_ok=True)
    THUMB_DIR.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(str(DB_PATH))
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=NORMAL")
    return db

def init_db(db: sqlite3.Connection):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS images (
            id              INTEGER PRIMARY KEY AUTOINCREMENT,
            file_path       TEXT UNIQUE NOT NULL,
            content_hash    TEXT NOT NULL DEFAULT '',
            file_name       TEXT,
            file_size       INTEGER DEFAULT 0,
            width           INTEGER DEFAULT 0,
            height          INTEGER DEFAULT 0,
            format          TEXT DEFAULT '',
            source_url      TEXT DEFAULT '',
            thumbnail_path  TEXT DEFAULT '',
            indexed_at      TEXT DEFAULT (datetime('now')),

            phash           TEXT DEFAULT '',
            dhash           TEXT DEFAULT '',
            color_histogram BLOB,
            edge_histogram  BLOB,

            ai_description  TEXT DEFAULT '',
            ai_tags         TEXT DEFAULT '[]',
            vision_feature  BLOB,
            clip_feature    BLOB,

            updated_at      TEXT DEFAULT (datetime('now')),
            UNIQUE(content_hash)
        );
        CREATE INDEX IF NOT EXISTS idx_hash    ON images(content_hash);
        CREATE INDEX IF NOT EXISTS idx_path     ON images(file_path);
        CREATE INDEX IF NOT EXISTS idx_phash    ON images(phash);

        CREATE VIRTUAL TABLE IF NOT EXISTS images_fts USING fts5(
            ai_description, ai_tags, file_name,
            content='images', content_rowid='id'
        );

        -- FTS5 外部内容表同步触发器：ai_description / ai_tags 更新时重建索引项
        CREATE TRIGGER IF NOT EXISTS images_ai_ins AFTER INSERT ON images BEGIN
            INSERT INTO images_fts(rowid, ai_description, ai_tags, file_name)
            VALUES (new.id, new.ai_description, new.ai_tags, new.file_name);
        END;
        CREATE TRIGGER IF NOT EXISTS images_ai_upd AFTER UPDATE OF
            ai_description, ai_tags, file_name ON images BEGIN
            DELETE FROM images_fts WHERE rowid = new.id;
            INSERT INTO images_fts(rowid, ai_description, ai_tags, file_name)
            VALUES (new.id, new.ai_description, new.ai_tags, new.file_name);
        END;
        CREATE TRIGGER IF NOT EXISTS images_ai_del AFTER DELETE ON images BEGIN
            DELETE FROM images_fts WHERE rowid = old.id;
        END;
    """)
    db.commit()

# ── 特征提取层 ─────────────────────────────────────────────

def compute_sha256_prefix(filepath: Path, block_size: int = 8192) -> str:
    h = hashlib.sha256()
    size = filepath.stat().st_size
    with open(filepath, "rb") as f:
        h.update(f.read(min(block_size, size)))
        if size > block_size * 2:
            f.seek(-block_size, os.SEEK_END)
            h.update(f.read(block_size))
    return h.hexdigest()

def extract_phash(filepath: Path) -> str:
    try:
        Image = _ensure_pil()
        ih    = _ensure_imagehash()
        img   = Image.open(filepath).convert("L").resize((32, 32), Image.LANCZOS)
        return str(ih.phash(img, hash_size=8))
    except Exception:
        return ""

def extract_color_histogram(filepath: Path, bins: int = 16) -> list[float]:
    try:
        cv2 = _ensure_cv2()
        np  = _ensure_np()
        img = cv2.imread(str(filepath))
        if img is None:
            return []
        hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
        H, W = hsv.shape[:2]

        regions = [
            (slice(0, H),             slice(0, W),             0.3),
            (slice(H//5, 4*H//5),     slice(W//5, 4*W//5),     0.5),
            (slice(0, H//4),          slice(W*3//10, W*7//10), 0.2),
        ]
        h_hist = np.zeros(bins); s_hist = np.zeros(bins); v_hist = np.zeros(bins)
        total_w = 0.0
        for ys, xs, w in regions:
            patch = hsv[ys, xs]
            if patch.size == 0:
                continue
            # numpy 向量化：一次性计算所有像素的 bin 索引
            h_ch = patch[:, :, 0].ravel().astype(np.float32)
            s_ch = patch[:, :, 1].ravel().astype(np.float32)
            v_ch = patch[:, :, 2].ravel().astype(np.float32)
            h_idx = np.minimum((h_ch / 180.0 * bins).astype(np.int32), bins - 1)
            s_idx = np.minimum((s_ch / 256.0 * bins).astype(np.int32), bins - 1)
            v_idx = np.minimum((v_ch / 256.0 * bins).astype(np.int32), bins - 1)
            h_hist += np.bincount(h_idx, minlength=bins) * w
            s_hist += np.bincount(s_idx, minlength=bins) * w
            v_hist += np.bincount(v_idx, minlength=bins) * w
            total_w += w * 3 * len(h_ch)
        if total_w <= 0:
            return []
        return (np.concatenate([h_hist, s_hist, v_hist]) / total_w).tolist()
    except Exception:
        return []

def extract_edge_histogram(filepath: Path) -> list[float]:
    try:
        cv2 = _ensure_cv2()
        img = cv2.imread(str(filepath), cv2.IMREAD_GRAYSCALE)
        if img is None:
            return []
        img = cv2.resize(img, (64, 64))
        gx = cv2.Sobel(img, cv2.CV_64F, 1, 0, ksize=3)
        gy = cv2.Sobel(img, cv2.CV_64F, 0, 1, ksize=3)
        mag, ang = cv2.cartToPolar(gx, gy, angleInDegrees=True)
        hist = [0.0] * 9
        for m, a in zip(mag.flatten(), ang.flatten()):
            if m < 0.05:
                hist[8] += 1e-6
            else:
                hist[min(int(a / 45.0), 7)] += m
        total = sum(hist)
        return [h / total for h in hist] if total > 0 else [0.0] * 9
    except Exception:
        return []

def generate_thumbnail(filepath: Path) -> str:
    try:
        Image = _ensure_pil()
        img   = Image.open(filepath)
        img.thumbnail((300, 300), Image.LANCZOS)
        name  = hashlib.md5(str(filepath).encode()).hexdigest()[:12] + ".jpg"
        dest  = THUMB_DIR / name
        if img.mode in ("RGBA", "P"):
            img = img.convert("RGB")
        img.save(dest, "JPEG", quality=75)
        return str(dest)
    except Exception:
        return ""

# ── 索引层 ──────────────────────────────────────────────────

def index_image(db: sqlite3.Connection, filepath: Path, source_url: str = "") -> bool:
    ext = filepath.suffix.lower().lstrip(".")
    if ext not in {"jpg","jpeg","png","webp","gif","bmp","tiff","tif","heic","heif"}:
        return False
    fsize = filepath.stat().st_size
    if fsize < 1024:
        return False
    content_hash = compute_sha256_prefix(filepath)
    cur = db.execute("SELECT id FROM images WHERE content_hash = ? OR file_path = ?",
                     (content_hash, str(filepath)))
    if cur.fetchone():
        return False

    phash_val = extract_phash(filepath)
    color     = extract_color_histogram(filepath)
    edge      = extract_edge_histogram(filepath)
    thumb     = generate_thumbnail(filepath)

    w, h = 0, 0
    try:
        Image = _ensure_pil()
        with Image.open(filepath) as im:
            w, h = im.size
    except Exception:
        pass

    db.execute("""
        INSERT INTO images (file_path, content_hash, file_name, file_size,
                            width, height, format, source_url, thumbnail_path,
                            phash, color_histogram, edge_histogram)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
    """, (
        str(filepath), content_hash, filepath.name, fsize,
        w, h, ext.upper(), source_url, thumb,
        phash_val,
        sqlite3.Binary(json.dumps(color).encode()) if color else None,
        sqlite3.Binary(json.dumps(edge).encode()) if edge else None,
    ))
    return True

def index_directory(db: sqlite3.Connection, directory: Path, verbose: bool = True):
    files = []
    for root, dirs, filenames in os.walk(directory):
        for fn in filenames:
            fp = Path(root) / fn
            if fp.suffix.lower() in {".jpg",".jpeg",".png",".webp",".gif",".bmp"}:
                files.append(fp)

    total = len(files)
    new_cnt = skip = 0
    t0 = time.time()

    if verbose:
        print(f"📸 扫描到 {total} 张图片，开始索引...\n")

    BATCH = 500  # 每500张提交一次，防止事务膨胀导致变慢
    for i, fp in enumerate(files):
        if verbose and (i + 1) % 100 == 0:
            elapsed = time.time() - t0
            rate = (i + 1) / elapsed if elapsed > 0 else 0
            print(f"  [{i+1:>5d}/{total}] 新增 {new_cnt:>5d} | 跳过 {skip:>5d} | "
                  f"{rate:.0f} 张/秒  | {fp.name[:40]}")
        if index_image(db, fp):
            new_cnt += 1
        else:
            skip += 1
        if (i + 1) % BATCH == 0:
            db.commit()

    db.commit()
    elapsed = time.time() - t0
    if verbose:
        print(f"\n✅ 索引完成: 新增 {new_cnt} | 已存在/跳过 {skip} | 耗时 {elapsed:.1f}s")
    return new_cnt, skip

# ── 搜索层 ──────────────────────────────────────────────────

def load_indexed(db: sqlite3.Connection) -> list[dict]:
    rows = db.execute("""
        SELECT id, file_path, file_name, file_size, width, height,
               format, source_url, thumbnail_path, indexed_at,
               phash, color_histogram, edge_histogram
        FROM images ORDER BY id
    """).fetchall()

    records = []
    for r in rows:
        rec = {
            "id": r[0], "file_path": r[1], "file_name": r[2],
            "file_size": r[3], "width": r[4], "height": r[5],
            "format": r[6], "source_url": r[7], "thumb": r[8],
            "indexed_at": r[9], "phash": r[10],
        }
        try: rec["color"] = json.loads(r[11]) if r[11] else []
        except Exception: rec["color"] = []
        try: rec["edge"] = json.loads(r[12]) if r[12] else []
        except Exception: rec["edge"] = []
        records.append(rec)
    return records

def hamming_hex(a: str, b: str) -> int:
    if not a or not b or len(a) != len(b):
        return 999
    return (int(a, 16) ^ int(b, 16)).bit_count()

def cosine(a: list[float], b: list[float]) -> float:
    if not a or not b or len(a) != len(b):
        return 0.0
    np = _ensure_np()
    va = np.array(a, dtype=np.float64)
    vb = np.array(b, dtype=np.float64)
    dot = np.dot(va, vb)
    na = np.linalg.norm(va); nb = np.linalg.norm(vb)
    return float(dot / (na * nb)) if na > 0 and nb > 0 else 0.0

def search_by_image(db: sqlite3.Connection,
                    query_path: Path,
                    topk: int = 24,
                    mode: str = "combined",
                    min_score: float = 0.25,
                    verbose: bool = True) -> list[dict]:
    """
    以图搜图核心算法
    ┌──────────────────────────────────────────────┐
    │ 融合分数 = pHash + 颜色 + 边缘（可配置权重）    │
    │ pHash 汉明距离 ≤5 加额外 0.15 奖励             │
    │ 综合分 ≥ min_score 才入选                      │
    └──────────────────────────────────────────────┘
    mode: "phash" | "color" | "edge" | "combined"
    """
    records = load_indexed(db)
    if not records:
        print("⚠️  索引为空，请先执行 `python3 ootd.py index`")
        return []

    q_phash = extract_phash(query_path)
    q_color = extract_color_histogram(query_path)
    q_edge  = extract_edge_histogram(query_path)

    if verbose:
        print(f"🔍 查询图: {query_path.name}")
        print(f"   pHash: {q_phash}")
        print(f"   颜色: {'✓' if q_color else '✗'} ({len(q_color)} 维)")
        print(f"   边缘: {'✓' if q_edge else '✗'} ({len(q_edge)} 维)")
        print(f"   候选库: {len(records)} 张\n")

    results = []
    for rec in records:
        phash_sim = phash_bonus = 0.0
        if q_phash and rec["phash"]:
            hd = hamming_hex(q_phash, rec["phash"])
            if hd <= 5:
                phash_sim = 1.0 - hd / 64.0
                phash_bonus = 0.15
            elif hd <= 10:
                phash_sim = max(0, 1.0 - hd / 64.0)
                phash_bonus = 0.08

        color_sim = cosine(q_color, rec["color"]) if q_color and rec["color"] else 0.0
        edge_sim  = cosine(q_edge, rec["edge"]) if q_edge and rec["edge"] else 0.0

        # 融合权重：phash | color | edge | combined
        w_p, w_c, w_e = 0.30, 0.35, 0.35
        if mode == "phash":
            w_p, w_c, w_e = 0.70, 0.15, 0.15
        elif mode == "color":
            w_p, w_c, w_e = 0.15, 0.70, 0.15
        elif mode == "edge":
            w_p, w_c, w_e = 0.15, 0.15, 0.70

        score = phash_sim * w_p + color_sim * w_c + edge_sim * w_e + phash_bonus
        if score < min_score:
            continue

        reasons = []
        if phash_sim > 0.8:     reasons.append("感知哈希高度匹配")
        elif phash_bonus > 0:   reasons.append("感知哈希相似")
        if color_sim > 0.6:     reasons.append("颜色分布接近")
        elif color_sim > 0.4:   reasons.append("色调相近")
        if edge_sim > 0.6:      reasons.append("边缘轮廓匹配")
        elif edge_sim > 0.4:    reasons.append("形状相似")

        results.append({
            **rec,
            "score":     round(min(score, 1.0), 4),
            "phash_sim": round(phash_sim, 4),
            "color_sim": round(color_sim, 4),
            "edge_sim":  round(edge_sim, 4),
            "reason":    " | ".join(reasons) if reasons else "综合特征相似",
        })

    results.sort(key=lambda x: x["score"], reverse=True)
    return results[:topk]

# ── CLIP 语义搜索层 ────────────────────────────────────────

def extract_clip_feature(filepath: Path):
    """用 fastembed CLIP 提取 512 维语义特征（L2 归一化，内积=余弦）"""
    model = _ensure_clip()
    np = _ensure_np()
    vec = list(model.embed([str(filepath)]))[0]
    vec = np.asarray(vec, dtype=np.float32)
    norm = np.linalg.norm(vec)
    return vec / norm if norm > 0 else vec

def clip_index(db: sqlite3.Connection, limit: int = 0, batch_size: int = 16) -> int:
    """对所有未提取 CLIP 特征的图片提取语义特征，写库并重建 faiss 索引"""
    import faiss as _faiss
    from tqdm import tqdm as _tqdm
    np = _ensure_np()

    sql = "SELECT id, file_path FROM images WHERE clip_feature IS NULL"
    if limit > 0:
        sql += f" LIMIT {limit}"
    rows = db.execute(sql).fetchall()

    valid = [(rid, p) for rid, p in rows if Path(p).exists()]
    if not valid:
        print("⚠️  没有需要提取 CLIP 特征的图片（或图片文件全部缺失）")
        print("   提示: 请先 `python3 ootd.py download` 恢复图片，再 `python3 ootd.py index`")
        return 0

    model = _ensure_clip()
    print(f"🧠 CLIP 语义索引：{len(valid)} 张图片（模型 {CLIP_MODEL_NAME}，512 维）")
    if len(valid) != len(rows):
        print(f"   ⚠️  跳过 {len(rows) - len(valid)} 张文件缺失")

    ids, vecs = [], []
    t0 = time.time()
    for i in _tqdm(range(0, len(valid), batch_size), desc="提取嵌入"):
        batch = valid[i:i + batch_size]
        try:
            embs = list(model.embed([str(p) for _, p in batch], batch_size=batch_size))
        except Exception as e:
            print(f"  ⚠️ 批次 {i} 失败: {e}")
            continue
        for (rid, _p), emb in zip(batch, embs):
            v = np.asarray(emb, dtype=np.float32)
            n = np.linalg.norm(v)
            v = v / n if n > 0 else v
            ids.append(rid)
            vecs.append(v)
            db.execute("UPDATE images SET clip_feature=? WHERE id=?",
                       (sqlite3.Binary(v.tobytes()), rid))
    db.commit()

    if not ids:
        print("⚠️  未能提取任何特征")
        return 0

    mat = np.stack(vecs).astype(np.float32)
    dim = mat.shape[1]
    index = _faiss.IndexIDMap2(_faiss.IndexFlatIP(dim))
    index.add_with_ids(mat, np.asarray(ids, dtype=np.int64))

    CLIP_INDEX_PATH.parent.mkdir(parents=True, exist_ok=True)
    _faiss.write_index(index, str(CLIP_INDEX_PATH))

    elapsed = time.time() - t0
    print(f"\n✅ CLIP 索引完成: {len(ids)} 张 | 维度 {dim} | 耗时 {elapsed:.1f}s")
    print(f"   💾 faiss 索引: {CLIP_INDEX_PATH}")
    return len(ids)

def clip_search(db: sqlite3.Connection, query_path: Path, topk: int = 24) -> list[dict]:
    """用 faiss 索引做 CLIP 语义相似搜索（毫秒级）"""
    import faiss as _faiss
    np = _ensure_np()

    if not CLIP_INDEX_PATH.exists():
        print("❌ 未找到 CLIP 索引，请先执行 `python3 ootd.py clip-index`")
        return []

    index = _faiss.read_index(str(CLIP_INDEX_PATH))
    q = extract_clip_feature(query_path)
    D, I = index.search(np.asarray([q], dtype=np.float32), topk)

    results = []
    for score, rid in zip(D[0], I[0]):
        if rid < 0:
            continue
        row = db.execute(
            "SELECT id, file_path, file_name, width, height, file_size, source_url "
            "FROM images WHERE id=?", (int(rid),)
        ).fetchone()
        if not row:
            continue
        results.append({
            "id": row[0], "file_path": row[1], "file_name": row[2],
            "width": row[3], "height": row[4], "file_size": row[5],
            "source_url": row[6], "score": round(float(score), 4),
        })
    return results

# ── AI 描述层（千问 VL）──────────────────────────────────────

AI_PROMPT = (
    "请用简体中文简要描述这张商品图片（鞋子/衣物类），"
    "包括款式、颜色、视角等关键特征，30-60字；"
    "然后给出3-5个标签。只输出 JSON，格式："
    "{\"description\": \"...\", \"tags\": [\"...\", \"...\"]}"
)


def _qwen_analyze(filepath: Path, api_key: str, model: str = "qwen-vl-plus",
                  timeout: int = 60) -> tuple[str, list[str]]:
    """调用千问 VL 生成图片描述+标签，返回 (description, tags)。失败抛异常。"""
    import base64, urllib.request

    b64 = base64.b64encode(filepath.read_bytes()).decode()
    mime = "image/jpeg"
    ext = filepath.suffix.lower().lstrip(".")
    if ext == "png":
        mime = "image/png"
    elif ext == "webp":
        mime = "image/webp"
    elif ext == "gif":
        mime = "image/gif"

    body = json.dumps({
        "model": model,
        "messages": [{"role": "user", "content": [
            {"type": "image_url",
             "image_url": {"url": f"data:{mime};base64,{b64}"}},
            {"type": "text", "text": AI_PROMPT},
        ]}],
        "max_tokens": 200,
        "temperature": 0.4,
    }).encode()

    req = urllib.request.Request(
        "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
        data=body,
        headers={"Authorization": f"Bearer {api_key}",
                 "Content-Type": "application/json"},
    )
    resp = json.load(urllib.request.urlopen(req, timeout=timeout))
    content = resp["choices"][0]["message"]["content"]

    # 优先解析纯 JSON；模型偶发在 JSON 前后加 ``` 围栏或说明文字
    text = content.strip()
    text = re.sub(r"^```(?:json)?\s*|\s*```$", "", text, flags=re.S)
    m = re.search(r"\{.*\}", text, flags=re.S)
    if m:
        try:
            obj = json.loads(m.group(0))
            desc = str(obj.get("description", "")).strip()
            tags = [str(t).strip() for t in obj.get("tags", []) if str(t).strip()]
            if desc or tags:
                return desc, tags
        except Exception:
            pass
    # 回退：期望 "描述|标签1,标签2" 格式
    parts = text.split("|", 1)
    desc = parts[0].strip()
    tags = [t.strip() for t in parts[1].split(",")] if len(parts) > 1 else []
    return desc, [t for t in tags if t]


def ai_describe(db: sqlite3.Connection, limit: int = 0, force: bool = False,
                model: str = "qwen-vl-plus", workers: int = 3,
                album: str = "") -> tuple[int, int, int]:
    """为图片生成 AI 描述+标签（断点续传，跳过已有描述）。

    返回 (成功数, 失败数, 跳过数)。
    """
    from concurrent.futures import ThreadPoolExecutor, as_completed

    api_key = os.environ.get("DASHSCOPE_API_KEY", "").strip()
    if not api_key:
        print("❌ 未配置 DASHSCOPE_API_KEY 环境变量")
        print("   请先设置: export DASHSCOPE_API_KEY=sk-...  (或加入 ~/.zshrc)")
        return 0, 0, 0

    cond = "" if force else "(ai_description = '' OR ai_description IS NULL)"
    if force:
        cond = "1=1"
    sql = f"SELECT id, file_path FROM images WHERE {cond} AND file_path != ''"
    if album:
        sql += " AND file_path LIKE ?"
    if limit > 0:
        sql += f" LIMIT {limit}"
    rows = db.execute(sql, (f"%{album}%",) if album else ()).fetchall()

    valid = [(rid, Path(p)) for rid, p in rows if Path(p).exists()]
    skipped = len(rows) - len(valid)
    if not valid:
        print("✅ 没有需要 AI 描述的图片")
        return 0, 0, skipped

    print(f"🤖 AI 描述：{len(valid)} 张图片（模型 {model}，并发 {workers}）")
    if skipped:
        print(f"   ⚠️  跳过 {skipped} 张文件缺失/已有描述")

    ok = fail = 0
    t0 = time.time()

    def work(item):
        rid, fp = item
        for attempt in range(3):
            try:
                desc, tags = _qwen_analyze(fp, api_key, model=model)
                return rid, desc, tags, None
            except Exception as e:
                if attempt == 2:
                    return rid, None, None, str(e)
                time.sleep(2 * (attempt + 1))
        return rid, None, None, "unknown"

    with ThreadPoolExecutor(max_workers=workers) as ex:
        futs = {ex.submit(work, it): it for it in valid}
        for i, fut in enumerate(as_completed(futs), 1):
            rid, desc, tags, err = fut.result()
            if err:
                fail += 1
                print(f"  ✗ [{i}/{len(valid)}] id={rid} 失败: {err[:80]}")
            else:
                tags_json = json.dumps(tags, ensure_ascii=False)
                try:
                    db.execute(
                        "UPDATE images SET ai_description=?, ai_tags=?, "
                        "updated_at=datetime('now') WHERE id=?",
                        (desc, tags_json, rid))
                except Exception as e:
                    fail += 1
                    print(f"  ✗ [{i}/{len(valid)}] id={rid} 写库失败: {e}")
                    print(f"    desc ascii: {ascii(desc)[:200]}")
                    print(f"    tags ascii: {ascii(tags_json)[:200]}")
                    continue
                ok += 1
                if i % 10 == 0 or i == len(valid):
                    db.commit()
                    el = time.time() - t0
                    print(f"  ✓ [{i}/{len(valid)}] 已描述 {ok} 张 | 失败 {fail} | "
                          f"{el:.0f}s")

    db.commit()
    elapsed = time.time() - t0
    print(f"\n✅ AI 描述完成: 成功 {ok} | 失败 {fail} | 耗时 {elapsed:.1f}s")
    print("   💡 可立即用 `python3 ootd.py text-search \"关键词\"` 搜索")
    return ok, fail, skipped


# ── 下载层 ──────────────────────────────────────────────────

def _launch_browser(p):
    """
    macOS ARM64 兼容启动：
    - 优先用 headless_shell（存在且未 SEGV 时）
    - 回退到系统 Chrome（channel="chrome"，版本通常更新、兼容性更好）
    - 回退到全功能 Chromium（executable_path）
    - 最后回退到 headless=False 的可见窗口
    """
    # 策略 1: 尝试默认 headless=True
    try:
        return p.chromium.launch(headless=True)
    except Exception:
        pass

    # 策略 2: 系统 Chrome（channel="chrome"）
    try:
        print("   🔧 使用系统 Chrome (headless shell 不可用)")
        return p.chromium.launch(channel="chrome", headless=True)
    except Exception:
        pass

    # 策略 3: 全功能 Chromium 的 executable_path
    if _CHROMIUM_FULL.exists():
        print("   🔧 使用全功能 Chromium (系统 Chrome 不可用)")
        return p.chromium.launch(
            headless=True,
            executable_path=str(_CHROMIUM_FULL),
            args=["--no-sandbox", "--disable-gpu"]
        )

    # 策略 4: 可见窗口模式
    print("   🔧 回退到非 headless 模式（将打开浏览器窗口）")
    return p.chromium.launch(headless=False)

def download_from_yupoo(album_url: str,
                        size: str = "thumb",
                        limit_subalbums: int = 0,
                        limit_images: int = 0) -> tuple[int, str]:
    """
    Playwright 无头浏览器提取图片链接 + urllib 下载。
    返回: (下载数量, 存储目录)
    """
    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("❌ 缺少 playwright: pip3 install playwright && playwright install chromium")
        return 0, ""

    parsed    = urlparse(album_url)
    site_name = parsed.netloc.split(".")[0] or "album"
    dest_dir  = BASE_DIR / site_name
    dest_dir.mkdir(parents=True, exist_ok=True)

    print(f"🌐 目标: {album_url}")
    print(f"📁 输出: {dest_dir}")
    print(f"📐 尺寸: {size}")

    total_dl = 0
    t0 = time.time()

    with sync_playwright() as p:
        browser = _launch_browser(p)
        context = browser.new_context(
            user_agent="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"
        )
        page = context.new_page()

        try:
            print("📂 解析首页...")
            page.goto(album_url, timeout=30000, wait_until="networkidle")
            page.wait_for_timeout(3000)

            subalbums = page.evaluate("""
                () => {
                    const seen = new Set();
                    const result = [];
                    document.querySelectorAll('a[href]').forEach(a => {
                        const href = a.href;
                        if (!href.includes('yupoo.com')) return;
                        if (href.includes('/large.') || href.includes('/thumb.')
                            || href.includes('/medium.') || href.includes('/small.')) return;
                        if (href === window.location.href) return;
                        const u = new URL(href);
                        const key = u.origin + u.pathname;
                        if (seen.has(key)) return;
                        seen.add(key);
                        const name = (a.textContent || '').trim().slice(0, 60)
                                  || a.querySelector('img')?.getAttribute('alt')?.trim()
                                  || u.pathname.split('/').pop()
                                  || 'sub';
                        result.push({name, url: href});
                    });
                    return result;
                }
            """)

            if not subalbums:
                subalbums = [{"name": site_name, "url": album_url}]

            print(f"   找到 {len(subalbums)} 个子相册/页面")
            if limit_subalbums > 0:
                subalbums = subalbums[:limit_subalbums]

            import urllib.request, urllib.error

            for si, sa in enumerate(subalbums):
                sa_name = re.sub(r'[<>:"/\\|?*\0]', '', sa["name"]).strip()[:100]
                sa_url  = sa["url"]
                print(f"\n  [{si+1}/{len(subalbums)}] {sa_name}")

                try:
                    page.goto(sa_url, timeout=30000, wait_until="networkidle")
                    page.wait_for_timeout(2000)

                    for _ in range(5):
                        page.evaluate("window.scrollTo(0, document.body.scrollHeight)")
                        page.wait_for_timeout(500)

                    images = page.evaluate("""
                        () => {
                            const imgs = [];
                            document.querySelectorAll('img').forEach(img => {
                                let src = img.src || img.dataset.src
                                       || img.getAttribute('data-src') || '';
                                if (src && src.includes('yupoo.com')
                                    && !src.includes('avatar') && !src.includes('icon'))
                                    imgs.push(src);
                            });
                            document.querySelectorAll('[style*="background"]').forEach(el => {
                                const m = (el.style.backgroundImage || '')
                                    .match(/url\\(['"]?(.+?)['"]?\\)/);
                                if (m && m[1].includes('yupoo.com')) imgs.push(m[1]);
                            });
                            return [...new Set(imgs)];
                        }
                    """)

                    print(f"      🖼️  {len(images)} 张")
                    if limit_images > 0:
                        images = images[:limit_images]

                    sub_dir = dest_dir / sa_name
                    sub_dir.mkdir(parents=True, exist_ok=True)

                    for ii, img_url in enumerate(images):
                        dl_url = img_url
                        if size == "thumb":
                            dl_url = re.sub(r'/large\.', '/thumb.', dl_url)
                            dl_url = re.sub(r'/medium\.', '/thumb.', dl_url)
                        elif size == "large":
                            dl_url = re.sub(r'/thumb\.', '/large.', dl_url)
                            dl_url = re.sub(r'/medium\.', '/large.', dl_url)

                        dest = sub_dir / f"{ii:04d}.jpg"
                        if dest.exists() and dest.stat().st_size > 5120:
                            total_dl += 1
                            continue

                        ok = False
                        for retry in range(3):
                            try:
                                req = urllib.request.Request(
                                    dl_url,
                                    headers={
                                        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
                                        "Referer": sa_url,
                                    }
                                )
                                with urllib.request.urlopen(req, timeout=30) as resp:
                                    if resp.status == 200:
                                        dest.write_bytes(resp.read())
                                        total_dl += 1
                                        ok = True
                                        break
                            except Exception:
                                if retry < 2:
                                    time.sleep(1)

                        if not ok and (ii < 3 or ii % 50 == 0):
                            print(f"        ⚠️ 下载失败: {img_url[:60]}")

                        if (ii + 1) % 50 == 0:
                            print(f"       进度: {ii+1}/{len(images)}")

                    print(f"      ✅ {sa_name}: 完成")

                except Exception as e:
                    print(f"      ❌ 失败: {e}")
                    continue

        finally:
            browser.close()

    elapsed = time.time() - t0
    print(f"\n✅ 下载完成: {total_dl} 张 | 耗时 {elapsed:.0f}s | 目录: {dest_dir}")
    return total_dl, str(dest_dir)

# ── CLI 入口 ────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(
        description="OOTD — 来图索图 · 图片索引与搜图工具",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
示例:
  python3 ootd.py download --url https://wuxincong2288.x.yupoo.com
  python3 ootd.py index
  python3 ootd.py search --query ~/Desktop/test.jpg --topk 20
  python3 ootd.py search --query ~/Desktop/test.jpg --mode color --min-score 0.3
  python3 ootd.py text-search "Nike Air"
  python3 ootd.py clip-index
  python3 ootd.py clip-search --query ~/Desktop/test.jpg --topk 20
  python3 ootd.py clean --dry-run
  python3 ootd.py status
        """
    )
    sub = parser.add_subparsers(dest="cmd", help="子命令")

    p_dl = sub.add_parser("download", help="从 Yupoo 相册下载图片")
    p_dl.add_argument("--url", default="https://wuxincong2288.x.yupoo.com",
                      help="Yupoo 相册地址")
    p_dl.add_argument("--size", choices=["thumb","medium","large"], default="thumb",
                      help="图片尺寸")
    p_dl.add_argument("--limit-subs", type=int, default=0,
                      help="限制子相册数")
    p_dl.add_argument("--limit-imgs", type=int, default=0,
                      help="每子相册限制图片数")
    p_dl.add_argument("--timeout", type=int, default=60,
                      help="页面/下载超时秒数 (默认 60)")
    p_dl.add_argument("--retries", type=int, default=3,
                      help="下载重试次数 (默认 3)")
    p_dl.add_argument("--output-dir", default="",
                      help="输出目录 (默认 ~/Pictures/Yupoo)")
    p_dl.add_argument("--visible", action="store_true",
                      help="显示浏览器窗口 (调试用)")
    p_dl.add_argument("--no-subalbum", action="store_true",
                      help="不遍历子相册，直接下载单页")

    p_idx = sub.add_parser("index", help="索引已下载的图片")
    p_idx.add_argument("--dir", default=str(BASE_DIR),
                       help=f"图片目录 (默认 {BASE_DIR})")
    p_idx.add_argument("--quiet", action="store_true", help="静默模式")

    p_s = sub.add_parser("search", help="以图搜图")
    p_s.add_argument("--query", "-q", required=True, help="查询图片路径")
    p_s.add_argument("--topk", type=int, default=24, help="返回结果数")
    p_s.add_argument("--mode", choices=["phash","color","edge","combined"],
                     default="combined", help="搜索模式 (默认 combined)")
    p_s.add_argument("--min-score", type=float, default=0.25,
                     help="最低相似度阈值 (默认 0.25)")
    p_s.add_argument("--json", action="store_true", help="JSON 输出")

    p_ts = sub.add_parser("text-search", help="全文搜索图片描述/标签 (FTS5)")
    p_ts.add_argument("query", help="搜索关键词")
    p_ts.add_argument("--topk", type=int, default=20, help="返回结果数")
    p_ts.add_argument("--json", action="store_true", help="JSON 输出")

    p_clean = sub.add_parser("clean", help="清理无效/重复索引记录")
    p_clean.add_argument("--dry-run", action="store_true",
                         help="预览模式，不实际删除")

    p_exp = sub.add_parser("export", help="导出索引为 CSV/JSON")
    p_exp.add_argument("--format", choices=["csv","json"], default="csv",
                       help="导出格式 (默认 csv)")
    p_exp.add_argument("--output", "-o", default="ootd_export.csv",
                       help="输出文件路径")
    p_exp.add_argument("--limit", type=int, default=0,
                       help="限制导出条数 (0=全部)")

    p_clip_idx = sub.add_parser("clip-index", help="提取 CLIP 语义特征并建 faiss 索引")
    p_clip_idx.add_argument("--limit", type=int, default=0,
                            help="限制本次提取数量 (0=全部未提取)")
    p_clip_idx.add_argument("--batch-size", type=int, default=16,
                            help="批次大小 (默认 16)")

    p_clip_s = sub.add_parser("clip-search", help="CLIP 语义以图搜图")
    p_clip_s.add_argument("--query", "-q", required=True, help="查询图片路径")
    p_clip_s.add_argument("--topk", type=int, default=24, help="返回结果数")
    p_clip_s.add_argument("--json", action="store_true", help="JSON 输出")

    p_ai = sub.add_parser("ai-describe", help="千问 VL 生成图片描述+标签（text-search 数据源）")
    p_ai.add_argument("--limit", type=int, default=0,
                      help="限制处理数量 (0=全部未描述)")
    p_ai.add_argument("--force", action="store_true",
                      help="重新生成已有描述的图片")
    p_ai.add_argument("--model", default="qwen-vl-plus",
                      choices=["qwen-vl-plus", "qwen-vl-max"],
                      help="千问视觉模型 (默认 qwen-vl-plus)")
    p_ai.add_argument("--workers", type=int, default=3,
                      help="并发数 (默认 3，注意 API 限流)")
    p_ai.add_argument("--album", default="",
                      help="只处理相册名包含该关键词的图片")

    sub.add_parser("status", help="查看索引统计")

    args = parser.parse_args()

    if args.cmd is None:
        parser.print_help()
        return

    db = get_db()
    init_db(db)

    if args.cmd == "download":
        download_from_yupoo(
            album_url=args.url, size=args.size,
            limit_subalbums=args.limit_subs, limit_images=args.limit_imgs,
        )
    elif args.cmd == "index":
        directory = Path(args.dir).expanduser()
        if not directory.exists():
            print(f"❌ 目录不存在: {directory}")
            sys.exit(1)
        index_directory(db, directory, verbose=not args.quiet)
    elif args.cmd == "search":
        query_path = Path(args.query).expanduser()
        if not query_path.exists():
            print(f"❌ 查询图片不存在: {query_path}")
            sys.exit(1)
        results = search_by_image(db, query_path, topk=args.topk,
                                  mode=args.mode, min_score=args.min_score)
        if args.json:
            print(json.dumps(results, ensure_ascii=False, indent=2, default=str))
        else:
            print(f"\n{'='*70}")
            print(f"  🎯 搜索结果 Top {len(results)} (mode={args.mode}, min_score={args.min_score})")
            print(f"{'='*70}\n")
            for rank, r in enumerate(results, 1):
                bar = "█" * int(r["score"] * 20) + "░" * (20 - int(r["score"] * 20))
                print(f"  #{rank:<3} [{bar}] {r['score']:.3f}")
                print(f"       📁 {r['file_name'][:60]}")
                print(f"       📐 {r['width']}×{r['height']} | {r['file_size']//1024}KB")
                print(f"       🏷️  {r['reason']}")
                if r["source_url"]:
                    print(f"       🔗 {r['source_url'][:80]}")
                print()
    elif args.cmd == "text-search":
        # FTS5 查询词需转义，避免引号/AND/OR 等特殊字符导致 SQL 报错
        fts_query = '"' + args.query.replace('"', '""') + '"'
        results = db.execute("""
            SELECT i.id, i.file_path, i.file_name, i.width, i.height,
                   i.file_size, i.source_url, i.ai_description, i.ai_tags
            FROM images i
            JOIN images_fts fts ON i.id = fts.rowid
            WHERE images_fts MATCH ?
            ORDER BY rank
            LIMIT ?
        """, (fts_query, args.topk)).fetchall()
        if args.json:
            out = [{"id": r[0], "file_name": r[2], "description": r[7],
                    "tags": r[8], "source_url": r[6]} for r in results]
            print(json.dumps(out, ensure_ascii=False, indent=2, default=str))
        else:
            print(f"\n{'='*70}")
            print(f"  🔎 文本搜索: \"{args.query}\" ({len(results)} 条)")
            print(f"{'='*70}\n")
            for row in results:
                print(f"  📁 {row[2][:60]}")
                if row[7]:
                    print(f"     📝 {row[7][:100]}")
                if row[8]:
                    print(f"     🏷️  {row[8][:100]}")
                if row[6]:
                    print(f"     🔗 {row[6][:80]}")
                print()
    elif args.cmd == "clean":
        stale = db.execute("SELECT id, file_path FROM images").fetchall()
        missing = [(r[0], r[1]) for r in stale if not Path(r[1]).exists()]
        if args.dry_run:
            print(f"🔍 预览模式: 发现 {len(missing)} 条无效记录（文件已删除）")
            for mid, path in missing[:20]:
                print(f"   🗑️  [{mid}] {path}")
            if len(missing) > 20:
                print(f"   ... 还有 {len(missing) - 20} 条")
        else:
            if missing:
                ids = [str(m[0]) for m in missing]
                placeholders = ','.join(['?'] * len(ids))
                db.execute(f"DELETE FROM images WHERE id IN ({placeholders})", ids)
                db.execute(f"DELETE FROM images_fts WHERE rowid IN ({placeholders})", ids)
                db.commit()
                print(f"✅ 已清理 {len(missing)} 条无效记录")
            else:
                print("✅ 无需清理，所有记录有效")
    elif args.cmd == "export":
        import csv as _csv
        sql = "SELECT file_name, file_path, width, height, file_size, format, source_url, indexed_at FROM images"
        if args.limit > 0:
            sql += f" LIMIT {args.limit}"
        rows = db.execute(sql).fetchall()
        out = Path(args.output)
        if args.format == "json":
            data = [{"file_name": r[0], "file_path": r[1], "width": r[2], "height": r[3],
                     "file_size": r[4], "format": r[5], "source_url": r[6], "indexed_at": r[7]}
                    for r in rows]
            out.write_text(json.dumps(data, ensure_ascii=False, indent=2, default=str))
        else:
            with open(out, "w", newline="", encoding="utf-8") as f:
                w = _csv.writer(f)
                w.writerow(["file_name", "file_path", "width", "height", "file_size", "format", "source_url", "indexed_at"])
                w.writerows(rows)
        print(f"✅ 导出 {len(rows)} 条 → {out}")
    elif args.cmd == "clip-index":
        clip_index(db, limit=args.limit, batch_size=args.batch_size)
    elif args.cmd == "clip-search":
        query_path = Path(args.query).expanduser()
        if not query_path.exists():
            print(f"❌ 查询图片不存在: {query_path}")
            sys.exit(1)
        results = clip_search(db, query_path, topk=args.topk)
        if args.json:
            print(json.dumps(results, ensure_ascii=False, indent=2, default=str))
        else:
            if not results:
                sys.exit(0)
            print(f"\n{'='*70}")
            print(f"  🧠 CLIP 语义搜索 Top {len(results)}")
            print(f"{'='*70}\n")
            for rank, r in enumerate(results, 1):
                print(f"  #{rank:<3} [{r['score']:.4f}] {r['file_name'][:60]}")
                print(f"       📐 {r['width']}×{r['height']} | {r['file_size']//1024}KB")
                if r["source_url"]:
                    print(f"       🔗 {r['source_url'][:80]}")
                print()
    elif args.cmd == "ai-describe":
        ai_describe(db, limit=args.limit, force=args.force,
                    model=args.model, workers=args.workers,
                    album=args.album)
    elif args.cmd == "status":
        total      = db.execute("SELECT COUNT(*) FROM images").fetchone()[0]
        with_phash = db.execute("SELECT COUNT(*) FROM images WHERE phash != ''").fetchone()[0]
        with_color = db.execute("SELECT COUNT(*) FROM images WHERE color_histogram IS NOT NULL").fetchone()[0]
        with_desc  = db.execute("SELECT COUNT(*) FROM images WHERE ai_description != ''").fetchone()[0]
        with_clip  = db.execute("SELECT COUNT(*) FROM images WHERE clip_feature IS NOT NULL").fetchone()[0]
        sizes      = db.execute("SELECT SUM(file_size) FROM images").fetchone()[0] or 0
        latest     = db.execute("SELECT MAX(indexed_at) FROM images").fetchone()[0] or "N/A"
        missing    = sum(1 for r in db.execute("SELECT file_path FROM images").fetchall()
                        if not Path(r[0]).exists())
        print(f"""
╔══════════════════════════════════╗
║        OOTD 索引进度            ║
╠══════════════════════════════════╣
║  图片总数:   {total:>6d}             ║
║  pHash:      {with_phash:>6d}             ║
║  颜色特征:   {with_color:>6d}             ║
║  AI描述:     {with_desc:>6d}             ║
║  CLIP语义:   {with_clip:>6d}             ║
║  文件缺失:   {missing:>6d}             ║
║  总大小:     {sizes/1024/1024:>8.1f} MB      ║
║  最后索引:   {str(latest)[:19]}  ║
║  数据库:     {DB_PATH}
╚══════════════════════════════════╝
""")

if __name__ == "__main__":
    main()
