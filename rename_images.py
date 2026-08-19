#!/usr/bin/env python3
"""重命名现有图片：{hash}_medium.jpg → {相册名}_{序号:02d}.jpg，同步更新数据库"""
import json, sqlite3
from pathlib import Path

Y = Path.home() / "Pictures" / "Yupoo"
M = Y / ".manifests"
DB_PATH = Path.home() / "Library/Application Support/OOTD/images.db"


def url_hash(url: str) -> str:
    return url.rstrip("/").split("/")[-2]


def friendly_name(key: str) -> str:
    idx = key.find("_")
    return key[idx + 1:].lstrip("_") if idx > 0 else key


def album_dir_key(key: str) -> str:
    if "__" in key:
        return key
    idx = key.find("_")
    return key[:idx] + "__" + key[idx + 1:] if idx > 0 else key


db = sqlite3.connect(str(DB_PATH))
renamed = 0
skipped = 0

for mf in sorted(M.glob("*.json")):
    key = mf.stem
    urls = json.loads(mf.read_text())
    # 按 hash 去重，得到顺序（与 restore.py 的 build_plan 一致）
    seen = set()
    hashes = []
    for u in urls:
        h = url_hash(u)
        if h in seen:
            continue
        seen.add(h)
        hashes.append(h)

    d = Y / album_dir_key(key)
    if not d.exists():
        continue
    name = friendly_name(key)

    for idx, h in enumerate(hashes, 1):
        old = d / f"{h}_medium.jpg"
        new = d / f"{name}_{idx:02d}.jpg"
        if old.exists():
            if new.exists():
                # 目标已存在（可能已重命名过），跳过
                skipped += 1
                continue
            old.rename(new)
            db.execute(
                "UPDATE images SET file_path=?, file_name=? WHERE file_path=?",
                (str(new), new.name, str(old)),
            )
            renamed += 1

db.commit()
db.close()
print(f"重命名 {renamed} 张，跳过 {skipped} 张")
