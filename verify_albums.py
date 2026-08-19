#!/usr/bin/env python3
"""批量验证 v2：区分「相册已删」与「下载失败」
数据源：results.jsonl（批量任务结果）+ .batch/album_urls.json（URL 映射）+ 本地目录
判定：抓相册页响应体，含 notfound.js → 已删；含图片 URL → 存在
"""
import json, os, re, subprocess
from concurrent.futures import ThreadPoolExecutor, as_completed

BATCH = "/Users/ootd/image_app/mac_new/.batch"
YUOOP_DIR = "/Users/ootd/Pictures/Yupoo"
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
IMG_SUFFIX = {".jpg", ".jpeg", ".png", ".webp"}

def local_count(d: str) -> int:
    n = 0
    for root, _, files in os.walk(d):
        for f in files:
            if os.path.splitext(f)[1].lower() in IMG_SUFFIX:
                n += 1
    return n

import importlib.util, threading
_spec = importlib.util.spec_from_file_location("ycd", "/Users/ootd/image_app/mac_new/yupoo_cascade_download.py")
_ycd = importlib.util.module_from_spec(_spec)
threading.Thread(target=lambda: None).start()  # no-op
_spec.loader.exec_module(_ycd)

def fetch_user_albums(user: str, max_n: int = 3) -> list[str]:
    """从用户分类页抓前 N 个相册 URL（带 uid 参数）"""
    try:
        cats = _ycd.parse_categories_http(user, 1)
        return [c["url"] for c in cats[:max_n]]
    except Exception:
        return []

def probe_album(url: str, retries: int = 2) -> dict:
    """返回 {notfound, img, size}；判定：404 页 = 小体积 + notfound；图片数 > 0 = 存在
    注意：Yupoo 反爬会在并发时偶发返回假 404，notfound 必须重试确认"""
    import time
    for attempt in range(retries + 1):
        try:
            r = subprocess.run(
                ["curl", "-s", "-A", UA, "--max-time", "15", url],
                capture_output=True, text=True, timeout=20)
            body = r.stdout
            imgs = len(re.findall(r'photo\.yupoo\.com/[a-z0-9]+/[a-f0-9]{8,}/', body))
            notfound = ("notfound" in body and len(body) < 25000)
            if imgs > 0:
                return {"notfound": False, "img": imgs, "size": len(body)}
            if notfound and attempt < retries:
                time.sleep(1.5 + attempt)  # 疑似反爬假 404，重试确认
                continue
            if notfound:
                return {"notfound": True, "img": 0, "size": len(body)}
        except Exception as e:
            return {"err": str(e)}
    return {"notfound": False, "img": 0, "size": 0}

# 1. 批量结果
results = {}
for line in open(f"{BATCH}/results.jsonl"):
    try:
        r = json.loads(line)
        results[r["user"]] = r
    except Exception:
        pass

# 2. URL 映射（用户 → [URLs]）
urlmap = json.load(open(f"{BATCH}/album_urls.json"))

# 3. 候选：批量报告 albums >= 5 且本地图片明显不足
cands = []
for user, r in results.items():
    albums = r.get("albums", 0)
    new_img = r.get("images_new", 0)
    if albums < 5:
        continue
    local = local_count(os.path.join(YUOOP_DIR, user)) if os.path.isdir(os.path.join(YUOOP_DIR, user)) else 0
    # 下载不全：本地图 < 相册数的一半 或 < 5
    if local < max(5, albums * 0.5):
        urls = list((urlmap.get(user) or {}).values())[:3]
        if not urls:
            urls = fetch_user_albums(user, 3)
        cands.append((user, albums, local, new_img, urls))

print(f"候选用户: {len(cands)}")

def verify(cand):
    user, albums, local, new_img, urls = cand
    if not urls:
        return (user, albums, local, new_img, ["无URL"], "? 缺URL映射")
    probes = [probe_album(u) for u in urls[:3]]
    notfound_n = sum(1 for p in probes if p.get("notfound"))
    img_total = sum(p.get("img", 0) for p in probes)
    if notfound_n == len(probes):
        verdict = "❌ 已删"
    elif any(p.get("img", 0) > 0 for p in probes):
        verdict = "⚠️ 存在(需补下)"
    else:
        verdict = f"? 异常(notfound={notfound_n}/{len(probes)}, img={img_total})"
    return (user, albums, local, new_img, [p.get("notfound") for p in probes], verdict)

out = []
with ThreadPoolExecutor(max_workers=3) as ex:
    for f in as_completed([ex.submit(verify, c) for c in cands]):
        out.append(f.result())

out.sort(key=lambda x: -x[1])
print(f"\n{'用户':<22}{'相册':>5}{'本地图':>7}{'批量新增':>7}  notfound       判定")
print("-" * 76)
cnt = {"deleted": 0, "alive": 0, "other": 0}
for user, albums, local, new_img, nf, v in out:
    print(f"{user:<22}{albums:>5}{local:>7}{new_img:>7}  {str(nf):<15}{v}")
    if "已删" in v: cnt["deleted"] += 1
    elif "存在" in v: cnt["alive"] += 1
    else: cnt["other"] += 1
print("-" * 76)
print(f"合计 {len(out)}: 已删 {cnt['deleted']} | 存在可补 {cnt['alive']} | 其他 {cnt['other']}")
