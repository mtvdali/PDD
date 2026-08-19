#!/usr/bin/env python3
"""
extract_album_urls.py — 提取已下载相册的 Yupoo 网址映射
=========================================================
扫描 ~/Pictures/Yupoo/<user>/<相册名>/ 目录结构，对每个用户请求
分类页解析相册 URL，生成 album_urls.json：

    {"user": {"相册名": "https://user.x.yupoo.com/albums/123", ...}, ...}

用法：
  python3 extract_album_urls.py [--out .batch/album_urls.json] [--users a,b] [--workers 8]
"""
from __future__ import annotations
import sys, json, time, argparse
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor, as_completed

sys.path.insert(0, str(Path(__file__).resolve().parent))
from yupoo_cascade_download import parse_categories_http

BASE   = Path.home() / "Pictures" / "Yupoo"
DEFAULT_OUT = Path(__file__).resolve().parent / ".batch" / "album_urls.json"


def local_albums(user: str) -> set[str]:
    """该用户本地已下载的相册目录名（兼容两级结构与 user__album 扁平结构）"""
    albums = set()
    d = BASE / user
    if d.is_dir():
        albums |= {p.name for p in d.iterdir() if p.is_dir() and not p.name.startswith(".")}
    for p in BASE.glob(f"{user}__*"):
        if p.is_dir():
            albums.add(p.name[len(user) + 2:])
    return albums


def fetch_user(user: str, max_pages: int = 3) -> dict[str, str]:
    """请求分类页，返回 {本地目录名: URL}（本地目录名 = sanitize(分类页名)）。
    所有本地相册目录名都找到则提前结束。"""
    from yupoo_cascade_download import sanitize
    want = local_albums(user)
    found: dict[str, str] = {}
    if not want:
        return found
    for pg in range(1, max_pages + 1):
        try:
            albums = parse_categories_http(user, pg)
        except Exception as e:
            print(f"   ⚠️ {user} 第{pg}页失败: {str(e)[:60]}")
            break
        if not albums:
            break
        for a in albums:
            sn = sanitize(a["name"])
            if sn in want:
                found[sn] = a["url"]
        # 全部本地相册已找到 → 提前结束
        if not (want - set(found)):
            break
    return found


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT)
    ap.add_argument("--users", default="")
    ap.add_argument("--workers", type=int, default=8)
    args = ap.parse_args()

    users_set = set()
    for p in BASE.iterdir():
        if not p.is_dir() or p.name.startswith("."):
            continue
        if "__" in p.name:
            # 扁平结构: user__album
            users_set.add(p.name.split("__")[0])
        else:
            # 两级结构: user/album/
            if any(x.is_dir() and not x.name.startswith(".") for x in p.iterdir()):
                users_set.add(p.name)
    users = sorted(users_set)
    if args.users:
        want = {u.strip() for u in args.users.split(",") if u.strip()}
        users = [u for u in users if u in want]
    print(f"📁 本地用户: {len(users)} 个")

    result: dict[str, dict[str, str]] = {}
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        futs = {pool.submit(fetch_user, u): u for u in users}
        for i, fut in enumerate(as_completed(futs), 1):
            u = futs[fut]
            try:
                m = fut.result()
                result[u] = m
                print(f"   [{i}/{len(users)}] {u}: {len(m)} 个相册", flush=True)
            except Exception as e:
                print(f"   [{i}/{len(users)}] {u}: ❌ {str(e)[:60]}", flush=True)

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(result, ensure_ascii=False, indent=1))
    n_albums = sum(len(v) for v in result.values())
    print(f"\n✅ 完成: {len(result)} 用户 / {n_albums} 相册 → {args.out}")
    print(f"   耗时 {time.time()-t0:.0f}s")


if __name__ == "__main__":
    main()
