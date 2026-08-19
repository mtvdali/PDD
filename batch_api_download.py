#!/usr/bin/env python3
"""批量 API 下载：37 个候选用户（有图未下载）"""
import importlib.util, json, os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
BASE = Path.home() / "Pictures" / "Yupoo"

spec = importlib.util.spec_from_file_location("ycd", "/Users/ootd/image_app/mac_new/yupoo_cascade_download.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

USERS = ["wei8889","gui1028","shunfa168","football","lcmy168","hengjiuxieye",
"sg168168","shenghui88","jidan543","sanhe88","caoxiecun","yj8866","hx2369699",
"junchenxieye","dongmanfengyun","thc686","cctv0594","putianxieye666","hongyuxieye",
"lidong88","0594688","hsxy66666666","sf9999","762040061","xingyuanxiechang","1828",
"xd9555","dibao9527","1605102247","qf3636","yida123","yuxin7577","zy6066",
"fengdesheng8986","smmuseke","alarm2011","xushengsportshoes"]

def fetch_albums(user, max_pages=8):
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

def api_album(user, aid):
    url = f"https://{user}.x.yupoo.com/api/web/albums/{aid}/show?uid=1&password="
    try:
        r = subprocess.run(["curl","-s","-A",UA,"-e",f"https://{user}.x.yupoo.com/albums/{aid}?uid=1",
                            "--max-time","15",url], capture_output=True, text=True, timeout=20)
        d = json.loads(r.stdout)
        data = d.get("data") or {}
        return data.get("list", []), data.get("total", 0)
    except Exception:
        return [], -1

def download(url, dest):
    if dest.exists() and dest.stat().st_size > 5120:
        return "skip"
    try:
        r = subprocess.run(["curl","-s","-A",UA,"--max-time","25",url],
                           capture_output=True, timeout=30)
        if r.returncode != 0 or len(r.stdout) < 2048:
            return "fail"
        dest.write_bytes(r.stdout)
        return "new"
    except Exception:
        return "fail"

def process_user(user, workers=4):
    albums = fetch_albums(user)
    if not albums:
        return f"{user}: 无相册列表"
    out_dir = BASE / user
    out_dir.mkdir(parents=True, exist_ok=True)
    total_api = new_dl = skip = fail = 0
    err = 0
    def work(album):
        aid = re.search(r"/albums/(\d+)", album["href"]).group(1)
        lst, total = api_album(user, aid)
        if total < 0:
            return album, None, -1
        album_dir = out_dir / re.sub(r'[\\/:*?"<>|]', '_', album["name"])
        album_dir.mkdir(parents=True, exist_ok=True)
        n_new = n_skip = n_fail = 0
        for item in lst:
            p = item.get("path", "")
            if not p: continue
            url = "https://photo.yupoo.com" + p
            ext = os.path.splitext(p)[1] or ".jpg"
            dest = album_dir / f"{item.get('sort', 0):04d}_{item.get('id')}{ext}"
            st = download(url, dest)
            if st == "new": n_new += 1
            elif st == "skip": n_skip += 1
            else: n_fail += 1
        return album, (total, n_new, n_skip, n_fail), None
    with ThreadPoolExecutor(max_workers=workers) as ex:
        futs = [ex.submit(work, a) for a in albums]
        for f in as_completed(futs):
            album, info, e = f.result()
            if info is None:
                err += 1
                continue
            total, n_new, n_skip, n_fail = info
            total_api += total; new_dl += n_new; skip += n_skip; fail += n_fail
    return (f"{user}: 相册{len(albums)} | 图片{total_api} | 新增{new_dl} | 跳过{skip} | 失败{fail} | API错误{err}")

if __name__ == "__main__":
    start = time.time()
    print("=" * 60)
    for user in USERS:
        line = process_user(user)
        print(line, flush=True)
        time.sleep(1.5)  # 用户间反爬间隔
    print(f"完成，总耗时 {int(time.time()-start)}s")
