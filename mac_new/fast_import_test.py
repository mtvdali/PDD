#!/usr/bin/env python3
"""批量导入测试：photoscript 一次导入整个相册目录（对比 osxphotos 逐文件）"""
import sys, time
from pathlib import Path
from photoscript import PhotosLibrary

def import_album_dir(d: Path, album_name: str) -> int:
    files = sorted(p for p in d.iterdir()
                   if p.is_file() and p.suffix.lower() in {".jpg", ".jpeg", ".png", ".webp"})
    pl = PhotosLibrary()
    album = None
    try:
        album = pl.album(album_name)
    except Exception:
        pass
    if album is None:
        album = pl.create_album(album_name)
    t0 = time.time()
    photos = pl.import_photos([str(f) for f in files], album=album,
                              skip_duplicate_check=True)
    return len(photos), time.time() - t0

if __name__ == "__main__":
    d = Path(sys.argv[1])
    name = sys.argv[2]
    n, elapsed = import_album_dir(d, name)
    print(f"{name}: {n} 张 用时 {elapsed:.1f}s")
