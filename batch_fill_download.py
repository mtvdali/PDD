#!/usr/bin/env python3
"""
batch_fill_download.py — 批量补全缺失 Yupoo 供应商相册图片
============================================================
对缺失/空目录的用户，用 Yupoo API (/api/web/albums/{id}/show) 取相册全部
原图并并发下载到 ~/Pictures/Yupoo/<user>/<相册名>/。

特性：
  - 增量：目标文件存在且 >5KB 跳过
  - 断点续跑：已完成用户写入 progress JSONL
  - 图片 8 线程并发下载，相册 API 4 并发
  - 用户列表来自 /tmp/final_users.json

用法：
  python3 batch_fill_download.py [--users u1,u2] [--workers 4]
  python3 batch_fill_download.py --status
"""
import argparse, importlib.util, json, os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime
from pathlib import Path

BASE = Path.home() / "Pictures" / "Yupoo"
PROGRESS = Path(__file__).resolve().parent / ".batch_fill_progress.jsonl"
LOG = Path(__file__).resolve().parent / ".batch_fill_download.log"
USER_LIST = Path("/tmp/final_users.json")
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"

spec = importlib.util.spec_from_file_location(
    "ycd", "/Users/ootd/image_app/mac_new/yupoo_cascade_download.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def log(msg: str):
    line = f"[{datetime.now():%H:%M:%S}] {msg}"
    print(line, flush=True)
    with open(LOG, "a") as f:
        f.write(line + "\n")


def api_album(user: str, aid: str):
    """取相册全部图片；返回 (list, total)。失败返回 ([], -1)"""
    url = f"https://{user}.x.yupoo.com/api/web/albums/{aid}/show?uid=1&password="
    try:
        r = subprocess.run(
            ["curl", "-s", "-A", UA, "-e",
             f"https://{user}.x.yupoo.com/albums/{aid}?uid=1",
             "--max-time", "20", url],
            capture_output=True, text=True, timeout=30)
        d = json.loads(r.stdout)
        data = d.get("data") or {}
        return data.get("list", []), data.get("total", 0)
    except Exception:
        return [], -1


IMG_MAGIC = (b"\xff\xd8", b"\x89PNG", b"RIFF")  # JPEG / PNG / WebP 文件头


def download(url: str, dest: Path, min_bytes: int = 5120) -> bool:
    if dest.exists() and dest.stat().st_size > min_bytes:
        return True
    try:
        # photo.yupoo.com 防盗链:必须带 Referer,否则返回 HTTP 567 错误页
        r = subprocess.run(["curl", "-s", "-A", UA, "-e", "https://x.yupoo.com/",
                           "--max-time", "30", url],
                           capture_output=True, timeout=40)
        if r.returncode != 0 or len(r.stdout) < min_bytes:
            return False
        if not r.stdout.startswith(IMG_MAGIC):
            return False  # 防假成功:非图片内容(错误页/HTML)一律丢弃
        dest.write_bytes(r.stdout)
        return True
    except Exception:
        return False


def list_albums(user: str, max_pages: int = 8):
    """翻页列出用户全部相册"""
    all_cats = []
    for pg in range(1, max_pages + 1):
        cats = m.parse_categories_http(user, pg)
        if not cats:
            break
        all_cats.extend(cats)
        if len(cats) < 60:
            break
        time.sleep(0.5)
    seen, uniq = set(), []
    for c in all_cats:
        if c["href"] not in seen:
            seen.add(c["href"])
            uniq.append(c)
    return uniq


def process_user(user: str, img_workers: int = 8):
    """下载单个用户全部相册图片，返回统计 dict"""
    out_dir = BASE / user
    out_dir.mkdir(parents=True, exist_ok=True)
    stats = {"albums": 0, "api_err": 0, "zero": 0, "new": 0, "skip": 0, "fail": 0}

    albums = list_albums(user)
    stats["albums"] = len(albums)
    if not albums:
        return stats

    # 相册 API 并发抓取
    album_data = []  # (name, [(path, sort, id), ...])
    def fetch(album):
        aid = re.search(r"/albums/(\d+)", album["href"]).group(1)
        lst, total = api_album(user, aid)
        return album["name"], lst, total

    with ThreadPoolExecutor(max_workers=4) as ex:
        futs = [ex.submit(fetch, a) for a in albums]
        for f in as_completed(futs):
            name, lst, total = f.result()
            if total < 0:
                stats["api_err"] += 1
                log(f"  [{user}] 相册「{name[:30]}」API 错误")
                continue
            if total == 0:
                stats["zero"] += 1
            album_data.append((name, lst))

    # 图片并发下载（全部相册任务压入线程池）
    def dl_task(album_name, item):
        p = item.get("path", "")
        if not p:
            return None, False, False
        if p.endswith("."):
            p += "jpg"  # 个别 path 空扩展名(如 d50bfa6d.),补 .jpg
        url = "https://photo.yupoo.com" + p
        ext = os.path.splitext(p)[1] or ".jpg"
        dest = out_dir / re.sub(r'[\\/:*?"<>|]', '_', album_name)[:160] / f"{item.get('sort', 0):04d}_{item.get('id')}{ext}"
        if dest.exists() and dest.stat().st_size > 5120:
            return dest, True, False   # skip
        dest.parent.mkdir(parents=True, exist_ok=True)
        ok = download(url, dest)
        return dest, False, not ok

    tasks = [(an, it) for an, lst in album_data for it in lst]
    with ThreadPoolExecutor(max_workers=img_workers) as ex:
        futs = [ex.submit(dl_task, an, it) for an, it in tasks]
        for f in as_completed(futs):
            dest, skipped, failed = f.result()
            if failed:
                stats["fail"] += 1
            elif skipped:
                stats["skip"] += 1
            else:
                stats["new"] += 1

    log(f"  [{user}] 完成: 相册 {stats['albums']} | 图片 新增 {stats['new']} 跳过 {stats['skip']} "
        f"失败 {stats['fail']} | 空相册 {stats['zero']} | API错 {stats['api_err']}")
    return stats


def load_done():
    done = set()
    if PROGRESS.exists():
        for line in PROGRESS.read_text().splitlines():
            line = line.strip()
            if line:
                try:
                    done.add(json.loads(line)["user"])
                except Exception:
                    pass
    return done


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--users", default=None, help="逗号分隔用户列表（默认用 final_users.json）")
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--status", action="store_true")
    ap.add_argument("--reset", action="store_true", help="清空已完成记录")
    args = ap.parse_args()

    if args.status:
        done = load_done()
        print(f"已完成用户数: {len(done)}")
        for u in sorted(done):
            print("  ", u)
        return

    if args.users:
        users = [u.strip() for u in args.users.split(",") if u.strip()]
    else:
        if not USER_LIST.exists():
            log(f"❌ 缺少用户列表 {USER_LIST}")
            sys.exit(1)
        users = json.loads(USER_LIST.read_text())

    if args.reset:
        PROGRESS.write_text("")
        log("已清空进度")

    done = load_done()
    todo = [u for u in users if u not in done]
    log(f"待下载用户 {len(todo)} / {len(users)}（已完成 {len(done)}）")

    t_all = time.time()
    for i, u in enumerate(todo, 1):
        log(f"[{i}/{len(todo)}] 开始下载用户: {u}")
        t0 = time.time()
        try:
            stats = process_user(u, args.workers)
            with open(PROGRESS, "a") as f:
                f.write(json.dumps({"user": u, "ts": datetime.now().isoformat(),
                                    **stats}) + "\n")
        except Exception as e:
            log(f"  [{u}] ❌ 异常: {e}")
        log(f"[{i}/{len(todo)}] {u} 耗时 {(time.time()-t0)/60:.1f}min")

    log(f"🏁 全部完成，总耗时 {(time.time()-t_all)/60:.1f}min")


if __name__ == "__main__":
    main()
