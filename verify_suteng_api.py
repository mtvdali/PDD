#!/usr/bin/env python3
"""用 Yupoo 官方 web API 核实相册真实图片数（无需登录/Playwright）
端点: /api/web/albums/{id}/show?uid=1&password=
"""
import importlib.util, json, os, re, subprocess, time
from concurrent.futures import ThreadPoolExecutor, as_completed

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"

spec = importlib.util.spec_from_file_location("ycd", "/Users/ootd/image_app/mac_new/yupoo_cascade_download.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

def album_total(aid: str) -> int:
    url = f"https://suteng888.x.yupoo.com/api/web/albums/{aid}/show?uid=1&password="
    try:
        r = subprocess.run(["curl", "-s", "-A", UA, "-e",
                            f"https://suteng888.x.yupoo.com/albums/{aid}",
                            "--max-time", "15", url],
                           capture_output=True, text=True, timeout=20)
        d = json.loads(r.stdout)
        data = d.get("data") or {}
        total = data.get("total", 0)
        # 超过 pageSize(120) 时需翻页，此处先取第一页的 total 字段（服务端已给总数）
        return total
    except Exception:
        return -1

# 抓相册列表
cats = m.parse_categories_http("suteng888", 1)
print(f"suteng888 相册数: {len(cats)}")
import re as _re
album_ids = []
for c in cats:
    aid = _re.search(r"/albums/(\d+)", c["href"])
    if aid:
        album_ids.append((c["name"], aid.group(1)))

# 本地已有图片（按目录）
def local_count(d: str) -> int:
    n = 0
    for root, _, files in os.walk(d):
        for f in files:
            if os.path.splitext(f)[1].lower() in {".jpg", ".jpeg", ".png", ".webp"}:
                n += 1
    return n

base = "/Users/ootd/Pictures/Yupoo/suteng888"

results = []
with ThreadPoolExecutor(max_workers=4) as ex:
    futs = {ex.submit(album_total, aid): (name, aid) for name, aid in album_ids}
    for f in as_completed(futs):
        name, aid = futs[f]
        results.append((name, aid, f.result()))

results.sort(key=lambda x: x[2])
print(f"\n{'相册名':<28}{'相册ID':>12}{'API总数':>8}")
print("-" * 52)
zero = one = more = 0
total_api = 0
for name, aid, t in results:
    if t == 0: zero += 1
    elif t == 1: one += 1
    else: more += 1
    total_api += max(t, 0)
    print(f"{name[:28]:<28}{aid:>12}{t:>8}")

print("-" * 52)
print(f"统计: 0图相册 {zero} | 1图相册 {one} | >1图相册 {more}")
print(f"API 声称图片总数: {total_api}")
print(f"本地已下载: {local_count(base)} 张")
