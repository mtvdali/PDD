#!/usr/bin/env python3
"""批量核实：用 API 查候选用户每相册真实图片数（不下载）"""
import importlib.util, json, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor, as_completed

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
spec = importlib.util.spec_from_file_location("ycd", "/Users/ootd/image_app/mac_new/yupoo_cascade_download.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

USERS = ["wei8889","gui1028","shunfa168","football","lcmy168","hengjiuxieye",
"sg168168","shenghui88","jidan543","sanhe88","caoxiecun","yj8866","hx2369699",
"junchenxieye","dongmanfengyun","thc686","cctv0594","putianxieye666","hongyuxieye",
"lidong88","0594688","hsxy66666666","sf9999","762040061","xingyuanxiechang","1828",
"xd9555","dibao9527","1605102247","qf3636","yida123","yuxin7577","zy6066",
"fengdesheng8986","smmuseke","alarm2011","xushengsportshoes"]

def album_total(user, aid):
    url = f"https://{user}.x.yupoo.com/api/web/albums/{aid}/show?uid=1&password="
    try:
        r = subprocess.run(["curl","-s","-A",UA,"-e",f"https://{user}.x.yupoo.com/albums/{aid}",
                            "--max-time","15",url], capture_output=True, text=True, timeout=20)
        d = json.loads(r.stdout)
        data = d.get("data") or {}
        return data.get("total", 0)
    except Exception:
        return -1

def fetch_albums(user, max_pages=6):
    albums, pg = [], 1
    while pg <= max_pages:
        cats = m.parse_categories_http(user, pg)
        if not cats: break
        albums.extend(cats)
        if len(cats) < 120: break
        pg += 1
    seen, uniq = set(), []
    for c in albums:
        if c["href"] not in seen:
            seen.add(c["href"]); uniq.append(c)
    return uniq

for user in USERS:
    try:
        albums = fetch_albums(user)
        if not albums:
            print(f"{user}: 无相册列表")
            continue
        ids = [re.search(r"/albums/(\d+)", a["href"]).group(1) for a in albums]
        with ThreadPoolExecutor(max_workers=4) as ex:
            tots = list(ex.map(lambda aid: album_total(user, aid), ids))
        zero = tots.count(0); one = tots.count(1)
        more = sum(1 for t in tots if t > 1)
        err = sum(1 for t in tots if t < 0)
        total = sum(max(t, 0) for t in tots)
        print(f"{user}: 相册{len(albums)} | 0图{zero} | 1图{one} | >1图{more} | API错误{err} | 图片总数{total}")
        sys.stdout.flush()
    except Exception as e:
        print(f"{user}: 处理失败 {e}")
        sys.stdout.flush()
