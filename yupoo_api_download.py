#!/usr/bin/env python3
"""Yupoo API 下载器：/api/web/albums/{id}/show 拿相册全部图片并补下缺失
用法: python3 yupoo_api_download.py <user> [--pages N] [--workers N]
"""
import argparse, importlib.util, json, os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
BASE = Path.home() / "Pictures" / "Yupoo"

spec = importlib.util.spec_from_file_location("ycd", "/Users/ootd/image_app/mac_new/yupoo_cascade_download.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

def api_album(user: str, aid: str):
    url = f"https://{user}.x.yupoo.com/api/web/albums/{aid}/show?uid=1&password="
    try:
        r = subprocess.run(["curl", "-s", "-A", UA, "-e",
                            f"https://{user}.x.yupoo.com/albums/{aid}?uid=1",
                            "--max-time", "15", url],
                           capture_output=True, text=True, timeout=20)
        d = json.loads(r.stdout)
        data = d.get("data") or {}
        return data.get("list", []), data.get("total", 0)
    except Exception:
        return [], -1

def download(url: str, dest: Path, min_kb: int = 0) -> bool:
    if dest.exists() and dest.stat().st_size > 5120:
        return True
    try:
        r = subprocess.run(["curl", "-s", "-A", UA, "--max-time", "25", url],
                           capture_output=True, timeout=30)
        if r.returncode != 0 or len(r.stdout) < min_kb * 1024:
            return False
        dest.write_bytes(r.stdout)
        return True
    except Exception:
        return False

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("user")
    ap.add_argument("--pages", type=int, default=3)
    ap.add_argument("--workers", type=int, default=4)
    args = ap.parse_args()
    user = args.user
    out_dir = BASE / user
    out_dir.mkdir(parents=True, exist_ok=True)

    # 1. 翻页抓全部相册
    albums = []
    for pg in range(1, args.pages + 1):
        cats = m.parse_categories_http(user, pg)
        albums.extend(cats)
        if len(cats) < 120:
            break
    # 去重
    seen, uniq = set(), []
    for c in albums:
        if c["href"] not in seen:
            seen.add(c["href"]); uniq.append(c)
    print(f"相册总数: {len(uniq)}")

    # 2. API 查每相册 + 下载缺失
    stats = {"0图": 0, "1图": 0, ">1图": 0, "api_err": 0}
    new_dl = skip = 0
    total_api = 0

    def process(album):
        aid = re.search(r"/albums/(\d+)", album["href"]).group(1)
        lst, total = api_album(user, aid)
        return album, lst, total

    with ThreadPoolExecutor(max_workers=args.workers) as ex:
        futs = [ex.submit(process, a) for a in uniq]
        for f in as_completed(futs):
            album, lst, total = f.result()
            name = album["name"][:30]
            if total < 0:
                stats["api_err"] += 1
                print(f"  [{name}] API 错误")
                continue
            if total == 0: stats["0图"] += 1
            elif total == 1: stats["1图"] += 1
            else: stats[">1图"] += 1
            total_api += total
            # 下载每张
            album_dir = out_dir / re.sub(r'[\\/:*?"<>|]', '_', album["name"])
            album_dir.mkdir(parents=True, exist_ok=True)
            for item in lst:
                p = item.get("path", "")
                if not p: continue
                url = "https://photo.yupoo.com" + p
                ext = os.path.splitext(p)[1] or ".jpg"
                dest = album_dir / f"{item.get('sort', 0):04d}_{item.get('id')}{ext}"
                if dest.exists() and dest.stat().st_size > 5120:
                    skip += 1
                elif download(url, dest):
                    new_dl += 1
                else:
                    print(f"    ✗ 下载失败: {p}")
            print(f"  [{name}] {total} 张 (相册内已下 {len(list(album_dir.iterdir())) if album_dir.exists() else 0})")

    print("\n" + "=" * 50)
    print(f"相册: {len(uniq)} | 0图 {stats['0图']} | 1图 {stats['1图']} | >1图 {stats['>1图']} | API错误 {stats['api_err']}")
    print(f"API 总数: {total_api} | 本次新增: {new_dl} | 跳过已有: {skip}")

if __name__ == "__main__":
    main()
