#!/usr/bin/env python3
"""
Yupoo 批量相册下载 v3.0 — 纯 requests 版（无浏览器依赖）
==========================================================
从 yupoo_albums.json 读取 7,999 个相册，HTML 解析提取图片 URL，多线程下载。

使用：
  python3 yupoo_batch_download_v3.py --limit 3          # 测试
  python3 yupoo_batch_download_v3.py                     # 全量
  python3 yupoo_batch_download_v3.py --start 100         # 续传

输出结构：
  ~/Pictures/Yupoo/{user}__{album_name}/
  每个相册一个 manifest (去重)，进度存 JSONL
"""

import os, re, sys, json, time, hashlib, argparse
from pathlib import Path
from urllib.parse import urlparse
from datetime import datetime
from concurrent.futures import ThreadPoolExecutor, as_completed

try:
    import requests as http
except ImportError:
    print("❌ pip3 install requests"); sys.exit(1)

# ── 配置 ──────────────────────────────────────────────────
BASE_DIR      = Path.home() / "Pictures" / "Yupoo"
ALBUMS_JSON   = Path(__file__).parent / "mac_new" / "Resources" / "yupoo_albums.json"
MANIFEST_DIR  = BASE_DIR / ".manifests"
PROGRESS_FILE = Path(__file__).parent / "_download_v3_progress.jsonl"

MIN_SIZE_KB   = 25
MAX_RETRIES   = 3
TIMEOUT       = 15
UA            = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                 "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")

MANIFEST_DIR.mkdir(parents=True, exist_ok=True)


# ── 工具 ──────────────────────────────────────────────────

def sanitize(name: str, max_len: int = 160) -> str:
    name = re.sub(r'[<>:"/\\|?*\0]', '', name)
    name = ' '.join(name.split())
    return name[:max_len].strip('. ') or f"album_{datetime.now():%H%M%S}"


def extract_user(url: str) -> str:
    host = urlparse(url).hostname or ""
    return host.replace(".x.yupoo.com", "").replace("x.yupoo.com", "").strip(".")


def get_manifest(user: str, album_name: str) -> set:
    safe = sanitize(album_name)
    path = MANIFEST_DIR / f"{user}__{safe}.json"
    if path.exists():
        try: return set(json.loads(path.read_text()))
        except: return set()
    return set()


def save_manifest(user: str, album_name: str, urls: set):
    safe = sanitize(album_name)
    (MANIFEST_DIR / f"{user}__{safe}.json").write_text(
        json.dumps(sorted(urls), ensure_ascii=False, indent=2))


def log_progress(entry: dict):
    with open(PROGRESS_FILE, "a") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")


def load_completed() -> set:
    completed = set()
    if PROGRESS_FILE.exists():
        with open(PROGRESS_FILE) as f:
            for line in f:
                if not line.strip(): continue
                try:
                    r = json.loads(line)
                    if r.get("status") == "done":
                        completed.add(r.get("album_key", ""))
                except: continue
    return completed


# ── HTML 图片提取 ─────────────────────────────────────────

def fetch_album_html(album_url: str) -> str | None:
    """获取相册页 HTML"""
    url = album_url.rstrip("/")
    if "?" not in url:
        url += "?uid=1&isSubCate=false&referrercate="

    for attempt in range(MAX_RETRIES):
        try:
            resp = http.get(url, timeout=TIMEOUT, headers={
                "User-Agent": UA,
                "Accept": "text/html,application/xhtml+xml,image/avif,image/webp,*/*;q=0.8",
                "Referer": "https://x.yupoo.com/",
            })
            if resp.status_code == 200:
                return resp.text
            if resp.status_code in (403, 429):
                time.sleep(2 ** attempt)
        except Exception:
            if attempt < MAX_RETRIES - 1:
                time.sleep(1)
    return None


def extract_image_urls(html: str) -> list[str]:
    """从 HTML 中提取所有 data-src 图片 URL"""
    # 匹配 data-src="https://photo.yupoo.com/.../thing.jpg" 等格式
    pattern = re.compile(r'data-src="(https://(?:photo|img)\.yupoo\.com/[^"]+)"')
    urls = pattern.findall(html)

    # 去重 + 过滤 logo/icon/square
    seen = set()
    result = []
    for u in urls:
        if u in seen: continue
        if any(s in u.lower() for s in ('logo', 'icon', '/square.', 'avatar')):
            continue
        seen.add(u)
        result.append(u)

    return result


# ── 图片下载 ──────────────────────────────────────────────

def convert_size(url: str, size: str) -> str:
    if size == "thumb":
        url = re.sub(r'/(big|large|medium)\.', '/thumb.', url)
        url = re.sub(r'/(big|large|medium)\.jpg', '/thumb.jpg', url)
    elif size == "medium":
        url = re.sub(r'/(big|large|thumb)\.', '/medium.', url)
        url = re.sub(r'/(big|thumb)\.jpg', '/medium.jpg', url)
    elif size == "large":
        url = re.sub(r'/(thumb|medium|small)\.', '/big.', url)
        url = re.sub(r'/(thumb|medium|small)\.jpg', '/big.jpg', url)
    return url


def download_one(idx_url: tuple, dest: Path, size: str, min_kb: int) -> bool:
    idx, url = idx_url
    download_url = convert_size(url, size)
    url_hash = hashlib.md5(url.encode()).hexdigest()[:10]
    ext = re.search(r'\.([a-z]{3,4})(?:\?|&|$)', url.lower())
    ext = ext.group(1) if ext else 'jpg'
    dest_file = dest / f"{idx:04d}_{url_hash}.{ext}"

    if dest_file.exists() and dest_file.stat().st_size > 5120:
        with open(dest_file, 'rb') as f:
            header = f.read(4)
        if header[:2] == b'\xff\xd8' or header[:4] == b'\x89PNG' or header[:4] == b'RIFF':
            return True
        dest_file.unlink()

    for attempt in range(MAX_RETRIES):
        try:
            resp = http.get(download_url, timeout=TIMEOUT, headers={
                "User-Agent": UA,
                "Referer": "https://x.yupoo.com/",
                "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
            })
            if resp.status_code == 200:
                content = resp.content
                if len(content) // 1024 >= min_kb:
                    dest_file.write_bytes(content)
                    return True
                return False
            if resp.status_code in (403, 429):
                time.sleep(2 ** attempt)
        except Exception:
            if attempt < MAX_RETRIES - 1:
                time.sleep(0.5)
    return False


# ── 相册处理 ──────────────────────────────────────────────

def process_album(album: dict, size: str, workers: int,
                  min_kb: int, completed: set) -> dict:
    album_name = album["name"]
    album_url  = album["url"]
    user       = extract_user(album_url)
    album_key  = f"{user}__{album_name}"

    result = {
        "album_key": album_key, "user": user,
        "album_name": album_name, "album_url": album_url,
        "status": "fail", "images_found": 0,
        "images_new": 0, "images_skipped": 0, "error": None, "total_files": 0,
        "time": datetime.now().isoformat(),
    }

    if album_key in completed:
        result["status"] = "skip_completed"
        return result

    save_dir = BASE_DIR / sanitize(f"{user}__{album_name}")
    save_dir.mkdir(parents=True, exist_ok=True)

    # 1. 获取 HTML
    html = fetch_album_html(album_url)
    if html is None:
        result["error"] = "获取 HTML 失败"
        return result

    # 2. 提取图片 URL
    img_urls = extract_image_urls(html)
    result["images_found"] = len(img_urls)

    if not img_urls:
        result["status"] = "done"; result["error"] = "无图片"
        return result

    # 3. Manifest 去重
    manifest = get_manifest(user, album_name)
    new_urls = [(i, u) for i, u in enumerate(img_urls) if u not in manifest]

    if not new_urls:
        result["status"] = "done"
        result["images_skipped"] = len(img_urls)
        # 统计已有文件
        nf = sum(1 for f in save_dir.iterdir()
                 if f.is_file() and f.suffix.lower() in ('.jpg','.jpeg','.png','.webp'))
        result["total_files"] = nf
        return result

    # 4. 多线程下载
    updated = set(manifest)
    downloaded = 0

    def _dl(item): return download_one(item, save_dir, size, min_kb)

    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = {pool.submit(_dl, item): item[1] for item in new_urls}
        for fut in as_completed(futures):
            if fut.result():
                downloaded += 1
                updated.add(futures[fut])  # 只记录成功下载的

    save_manifest(user, album_name, updated)

    result["status"] = "done"
    result["images_new"] = downloaded
    result["images_skipped"] = len(img_urls) - downloaded

    nf = sum(1 for f in save_dir.iterdir()
             if f.is_file() and f.suffix.lower() in ('.jpg','.jpeg','.png','.webp'))
    result["total_files"] = nf
    return result


# ── 主流程 ────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(description="Yupoo 批量相册下载 v3.0 (纯 requests)")
    parser.add_argument("--limit", type=int, default=0, help="限制处理相册数（0=不限制）")
    parser.add_argument("--start", type=int, default=0, help="从第 N 个相册开始")
    parser.add_argument("--size", choices=["thumb","medium","large"], default="thumb")
    parser.add_argument("--workers", type=int, default=8, help="并发下载线程数 (默认 8)")
    parser.add_argument("--min-size", type=int, default=5, help="最小图片 KB（过滤系统图）")
    parser.add_argument("--timeout", type=int, default=15, help="请求超时秒数 (默认 15)")
    parser.add_argument("--retries", type=int, default=3, help="重试次数 (默认 3)")
    parser.add_argument("--output-dir", default="",
                        help="输出目录 (默认 ~/Pictures/Yupoo)")
    parser.add_argument("--json", default=str(ALBUMS_JSON))
    parser.add_argument("--dry-run", action="store_true", help="预览模式")
    parser.add_argument("--no-manifest", action="store_true", help="不使用 manifest 去重")
    parser.add_argument("--rate-limit", type=float, default=0, help="请求间隔秒数 (0=不限)")
    parser.add_argument("--status", action="store_true", help="仅显示进度统计")
    args = parser.parse_args()

    # 更新全局配置
    global TIMEOUT, MAX_RETRIES, BASE_DIR
    TIMEOUT = args.timeout
    MAX_RETRIES = args.retries
    if args.output_dir:
        BASE_DIR = Path(args.output_dir).expanduser()

    json_path = Path(args.json)
    if not json_path.exists():
        print(f"❌ 找不到: {json_path}"); sys.exit(1)

    with open(json_path) as f:
        albums = json.load(f)

    if args.status:
        completed = load_completed()
        print(f"📊 进度统计")
        print(f"   总相册: {len(albums)}")
        print(f"   已完成: {len(completed)}")
        print(f"   待处理: {len(albums) - len(completed)}")
        print(f"   输出:   {BASE_DIR}")
        return

    print(f"📋 读取到 {len(albums)} 个相册")

    if args.start > 0:
        albums = albums[args.start:]
        print(f"   从 #{args.start+1} 开始")
    if args.limit > 0:
        albums = albums[:args.limit]
        print(f"   限制前 {args.limit} 个")

    if args.dry_run:
        print(f"🔍 预览模式: {len(albums)} 个相册")
        for a in albums[:30]:
            print(f"   {extract_user(a['url'])}/{a['name'][:50]}")
        if len(albums) > 30:
            print(f"   ... 还有 {len(albums)-30} 个")
        return

    completed = set() if args.no_manifest else load_completed()
    if completed:
        print(f"📌 已完成: {len(completed)} 个相册")

    remaining = [a for a in albums
                 if f"{extract_user(a['url'])}__{a['name']}" not in completed]
    print(f"📊 待处理: {len(albums)} 个 ({len(remaining)} 个待下载)")
    print(f"📁 输出: {BASE_DIR}")
    print(f"📐 尺寸: {args.size} | 🔧 并发: {args.workers} | ⏱ 超时: {args.timeout}s | 🔄 重试: {args.retries}\n")

    BASE_DIR.mkdir(parents=True, exist_ok=True)

    total_new = 0; total_skip = 0
    start_time = time.time()

    for idx, album in enumerate(albums, 1):
        album_name = album["name"]
        album_url  = album["url"]
        user       = extract_user(album_url)

        print(f"[{idx}/{len(albums)}] {user}/{album_name[:50]}")
        try:
            result = process_album(album, args.size, args.workers,
                                   args.min_size, completed)
            log_progress(result)

            if result["status"] == "done":
                total_new  += result.get("images_new", 0)
                total_skip += result.get("images_skipped", 0)
                print(f"    📥 +{result['images_new']}/{result['images_found']} 张"
                      f" (目录共 {result['total_files']} 张)")
            elif result["status"] == "skip_completed":
                print(f"    ⏭️  已完成")
            else:
                print(f"    ❌ {result.get('error', '未知')}")
        except Exception as e:
            err = {"album_key": f"{user}__{album_name}",
                   "status": "fail", "error": str(e),
                   "time": datetime.now().isoformat()}
            log_progress(err)
            print(f"    ❌ 异常: {e}")

        if idx % 50 == 0:
            elapsed = time.time() - start_time
            print(f"\n  {'='*50}")
            print(f"  📊 [{idx}/{len(albums)}] +{total_new} | ⏭{total_skip} | "
                  f"{elapsed/60:.1f}min | {idx/(elapsed/60):.1f}相册/min")
            print(f"  {'='*50}\n")

    elapsed = time.time() - start_time
    print(f"\n{'='*60}")
    print(f"✅ 完成！处理 {len(albums)} 相册 | +{total_new} 张 | ⏭{total_skip} | "
          f"{elapsed/3600:.1f}h ({elapsed/60:.1f}min)")
    print(f"📁 {BASE_DIR}")
    print(f"📝 日志: {PROGRESS_FILE}")
    print(f"{'='*60}")


if __name__ == "__main__":
    main()
