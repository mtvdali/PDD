#!/usr/bin/env python3
"""
Yupoo 瀑布流下载脚本 v4.1 — 多线程并行 + 后台模式
==================================================
功能：
  1. Playwright 渲染相册页，提取所有子相册和图片 URL
  2. 多线程并行下载图片（子相册间并行）
  3. 后台下载模式（--daemon），实时进度文件
  4. 交互式命令：status / resume / list

使用：
  python3 yupoo_cascade_download.py --user aa-fuxiang --pages 2
  python3 yupoo_cascade_download.py --daemon --user aa-fuxiang
  python3 yupoo_cascade_download.py --status
  python3 yupoo_cascade_download.py --resume

依赖：
  pip3 install playwright requests
  playwright install chromium
"""

from __future__ import annotations
import os, sys, re, json, time, hashlib, argparse, threading, signal
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime

# ── 第三方依赖 ─────────────────────────────────────────────
try:
    from playwright.sync_api import sync_playwright
except ImportError:
    print("❌ pip3 install playwright && playwright install chromium"); sys.exit(1)
try:
    import requests
except ImportError:
    print("❌ pip3 install requests"); sys.exit(1)

# ── 配置 ───────────────────────────────────────────────────
BASE_DIR      = Path.home() / "Pictures" / "Yupoo"
MANIFEST_DIR  = BASE_DIR / ".manifests"
PROGRESS_DIR  = BASE_DIR / ".progress"
MANIFEST_DIR.mkdir(parents=True, exist_ok=True)
PROGRESS_DIR.mkdir(parents=True, exist_ok=True)

MIN_SIZE_KB   = 25
MAX_RETRIES   = 3
TIMEOUT       = 20
USER_AGENT    = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
)

# HTTP 直连解析/下载用请求头
HEADERS = {
    "User-Agent": USER_AGENT,
    "Referer": "https://x.yupoo.com/",
    "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
    "Accept-Language": "zh-CN,zh;q=0.9",
    "Cache-Control": "no-cache",
}

# 全局停止标志（优雅关闭）
_stop_event = threading.Event()

# 尺寸参数 → Yupoo 实际变体（large=原图 big，thumb=缩略图 small）
def _variant_for(size: str) -> str:
    return {"large": "big", "medium": "medium", "thumb": "small"}.get(size, "big")


def _http_get(url: str, retries: int = 3, timeout: int = TIMEOUT) -> requests.Response | None:
    """带重试的 GET（DNS/网络偶发失败时重试）"""
    for attempt in range(retries + 1):
        try:
            resp = requests.get(url, timeout=timeout, headers=HEADERS)
            if resp.status_code == 200:
                return resp
            if resp.status_code in (403, 429):
                time.sleep(1 + attempt)
                continue
            return resp
        except Exception as e:
            if attempt < retries:
                print(f"   ⚠️ 请求失败（{str(e)[:60]}），重试 {attempt + 1}/{retries}")
                time.sleep(1 + attempt)
            else:
                print(f"   ❌ 请求最终失败: {str(e)[:80]}")
    return None

def sanitize(name: str, max_len: int = 180) -> str:
    name = re.sub(r'[<>:"/\\|?*\0]', '', name)
    name = ' '.join(name.split())
    return name[:max_len].strip('. ') or f"album_{datetime.now():%H%M%S}"

# ── Manifest ────────────────────────────────────────────────
def manifest_path(user: str, album_name: str) -> Path:
    return MANIFEST_DIR / f"{user}_{sanitize(album_name)}.json"

def get_manifest(user: str, album_name: str) -> set:
    p = manifest_path(user, album_name)
    return set(json.loads(p.read_text())) if p.exists() else set()

def save_manifest(user: str, album_name: str, urls: set):
    manifest_path(user, album_name).write_text(json.dumps(sorted(urls), ensure_ascii=False))

# ── 进度文件 ────────────────────────────────────────────────
def progress_path(user: str) -> Path:
    return PROGRESS_DIR / f"{user}_progress.json"

def load_progress(user: str) -> dict:
    p = progress_path(user)
    if p.exists():
        return json.loads(p.read_text())
    return {"status": "idle", "albums_total": 0, "albums_done": 0,
            "images_total": 0, "images_done": 0, "images_skip": 0,
            "started_at": None, "updated_at": None, "current_album": ""}

def save_progress(user: str, data: dict):
    data["updated_at"] = datetime.now().isoformat()
    progress_path(user).write_text(json.dumps(data, ensure_ascii=False, indent=2))

# ── Playwright: 相册页提取 ─────────────────────────────────

def scroll_and_scrape_album(page, album_url: str, variant: str = "big",
                             max_scrolls: int = 20) -> list[str]:
    """打开相册 → 滚动触发懒加载 → 提取所有图片 URL（按目标变体构造）"""
    page.goto(album_url, timeout=30000, wait_until="domcontentloaded")
    page.wait_for_timeout(2000)

    prev_count = 0
    stable_count = 0

    for _ in range(max_scrolls):
        # 滚动实际滚动容器（Yupoo 相册页懒加载容器可能不是 window），并滚到最后一个元素
        page.evaluate("""
            () => {
                const scroller = (() => {
                    const all = document.querySelectorAll('*');
                    let best = null;
                    for (const el of all) {
                        if (el.scrollHeight > el.clientHeight + 200) {
                            if (!best || el.scrollHeight > best.scrollHeight) best = el;
                        }
                    }
                    return best || document.scrollingElement || document.documentElement;
                })();
                scroller.scrollTop = scroller.scrollHeight;
                const imgs = document.querySelectorAll('img');
                if (imgs.length) imgs[imgs.length - 1].scrollIntoView({block: 'end'});
                window.scrollTo(0, document.body.scrollHeight);
            }
        """)
        page.wait_for_timeout(1500)

        count = page.evaluate("""
            () => {
                const srcs = new Set();
                const attrs = ['data-src','data-original','data-url','data-lazy','src'];
                document.querySelectorAll('img').forEach(img => {
                    for (const a of attrs) {
                        const src = img.getAttribute(a) || '';
                    if (src && (src.includes('yupoo') || src.includes('photo'))
                        && !src.includes('logo') && !src.includes('icon')
                        && !src.includes('/square.') && !src.includes('/small.')) {
                        srcs.add(src);
                    }
                    }
                });
                if (srcs.size === 0) {
                    var m = document.body.innerHTML.match(/\\/\\/photo\\.yupoo\\.com\\/[^"|<>\\s]+/gi);
                    if (m) m.forEach(u => srcs.add(u));
                }
                return srcs.size;
            }
        """)

        if count > prev_count:
            prev_count = count; stable_count = 0
        else:
            stable_count += 1
            if stable_count >= 2: break

    img_urls = page.evaluate("""
        () => {
            const results = new Set();
            const target = '__VARIANT__';
            const add = (src) => {
                if (!src) return;
                if (src.startsWith('//')) src = 'https:' + src;
                if (src.includes('logo') || src.includes('icon')) return;
                if (src.includes('photo.yupoo.com') || src.includes('yupoo.com')) {
                    src = src.replace(/\/(medium|small|thumb|big)\.(jpe?g|png|webp)/gi, '/' + target + '.$2');
                    results.add(src);
                }
            };
            const attrs = ['data-src','data-original','data-url','data-lazy','src'];
            document.querySelectorAll('img').forEach(img => {
                for (const a of attrs) {
                    add(img.getAttribute(a) || '');
                }
            });
            // HTML || 分隔格式
            return [...results];
        }
    """.replace('__VARIANT__', variant))
    return img_urls


def parse_categories_albums(page, user: str, page_num: int = 1) -> list[dict]:
    """解析分类页，返回子相册列表"""
    url = f"https://{user}.x.yupoo.com/categories"
    if page_num > 1: url += f"?page={page_num}"

    page.goto(url, timeout=30000, wait_until="domcontentloaded")
    page.wait_for_timeout(2000)

    for _ in range(3):
        page.evaluate("window.scrollTo(0, document.body.scrollHeight)")
        page.wait_for_timeout(1000)

    albums = page.evaluate(f"""
        () => {{
            const results = new Map();
            document.querySelectorAll('a.album__main[title]').forEach(a => {{
                const title = a.getAttribute('title') || '';
                let href = a.getAttribute('href') || '';
                href = href.split('?')[0].split('&')[0];
                if (href.includes('/albums/')) {{
                    results.set(href, title);
                }}
            }});
            return [...results.entries()].map(([href, title]) => ({{
                name: title || href.split('/').pop(),
                url: 'https://{user}.x.yupoo.com' + href.split('?')[0]
                       + '?uid=1&isSubCate=false&referrercate=',
                href: href
            }}));
        }}
    """)
    return albums

# ── 下载 ────────────────────────────────────────────────────

# ── HTTP 直连解析（SSR 页面，无需浏览器）──────────────────

def parse_categories_http(user: str, page_num: int = 1) -> list[dict]:
    """HTTP 直连解析分类页，返回子相册列表（Yupoo 为服务端渲染，curl 即可拿到全部相册）"""
    url = f"https://{user}.x.yupoo.com/categories"
    if page_num > 1:
        url += f"?page={page_num}"
    resp = _http_get(url)
    if resp is None:
        return []
    html = resp.text

    albums = []
    for m in re.finditer(
            r'<a\s+class="album__main"\s+title="([^"]*)"\s+href="(/albums/[0-9]+)[^"]*"',
            html, re.S):
        title, href = m.group(1), m.group(2)
        albums.append({
            "name": title or href.split("/")[-1],
            "url": (f"https://{user}.x.yupoo.com{href.split('?')[0]}"
                    f"?uid=1&isSubCate=false&referrercate="),
            "href": href.split("?")[0],
        })
    return albums


def scrape_album_http(album_url: str, variant: str = "big") -> list[str]:
    """HTTP 直连提取相册页图片 URL（SSR 首屏，按目标变体构造，big 优先）"""
    resp = _http_get(album_url)
    if resp is None:
        return []
    html = resp.text

    m_user = re.search(r'https?://([a-z0-9]+)\.x\.yupoo\.com', album_url)
    user = m_user.group(1) if m_user else ""

    found = {}  # base -> (priority, ext)
    for m in re.finditer(
            r'photo\.yupoo\.com/[a-z0-9]+/([a-f0-9]{8,})/(big|medium|small|thumb)\.(jpe?g|png|webp)',
            html):
        h, size, ext = m.group(1), m.group(2), m.group(3)
        # 跳过 logo/图标类资源
        if size in ("small",):
            continue
        rank = {"big": 0, "medium": 1, "thumb": 2}.get(size, 3)
        if h not in found or rank < found[h][0]:
            found[h] = (rank, ext)

    results = []
    for h, (_, ext) in found.items():
        results.append(f"https://photo.yupoo.com/{user}/{h}/{variant}.{ext}")
    return results


def fetch_with_session(url: str) -> bytes | None:
    import urllib3
    urllib3.disable_warnings()
    for attempt in range(MAX_RETRIES + 1):
        if _stop_event.is_set(): return None
        try:
            resp = requests.get(url, timeout=TIMEOUT + attempt * 10, headers={
                "User-Agent": USER_AGENT,
                "Referer": "https://x.yupoo.com/",
                "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
                "Accept-Language": "zh-CN,zh;q=0.9",
                "Cache-Control": "no-cache",
            })
            if resp.status_code == 200 and len(resp.content) > 10240:
                return resp.content
            if resp.status_code == 200 and len(resp.content) <= 10240:
                print(f"      ⚠️ 空响应: {url[:60]} size={len(resp.content)}")
            if resp.status_code in (403, 429):
                time.sleep(2 ** attempt)
        except Exception as e:
            if attempt < MAX_RETRIES:
                time.sleep(1)
            else:
                print(f"      ❌ 下载失败: {url[:60]} - {e}")
    return None


def download_one(idx_url: tuple, dest: Path, min_kb: int = MIN_SIZE_KB) -> bool:
    idx, url = idx_url
    url_hash = hashlib.md5(url.encode()).hexdigest()[:10]
    ext = re.search(r'\.([a-z]{3,4})(?:\?|&|$)', url.lower())
    ext = ext.group(1) if ext else 'jpg'
    dest_file = dest / f"{idx:04d}_{url_hash}.{ext}"

    if dest_file.exists() and dest_file.stat().st_size > 5120:
        # 验证文件头（排除空文件/HTML错误页）
        with open(dest_file, 'rb') as f:
            header = f.read(4)
        if header[:2] == b'\xff\xd8' or header[:4] == b'\x89PNG' or header[:4] == b'RIFF':
            return True
        # 无效文件，删除并重新下载
        dest_file.unlink()

    content = fetch_with_session(url)
    if content is None: return False
    if len(content) // 1024 < min_kb: return False
    dest_file.write_bytes(content)
    return True


class ParallelDownloader:
    """多线程并行下载管理器 — 线程安全"""

    def __init__(self, user: str, base_dir: Path, workers: int, min_kb: int,
                 on_progress=None):
        self.user = user
        self.base_dir = base_dir
        self.workers = workers
        self.min_kb = min_kb
        self.on_progress = on_progress
        self._lock = threading.Lock()
        self.total_done = 0
        self.total_skip = 0

    def download_all(self, album_tasks: list[dict]) -> tuple[int, int]:
        """
        album_tasks: [{"album": dict, "user": str, "manifest": set, "img_urls": list}, ...]
        并行下载所有子相册的图片
        """
        # 构建所有下载任务
        all_jobs = []  # [(idx_url, dest_dir, album_name), ...]
        album_urls_map = {}  # album_name -> set of urls

        for task in album_tasks:
            album = task["album"]
            manifest = task["manifest"]
            img_urls = task["img_urls"]
            # 去重: 按 hash 合并 big/medium/small 变体，只保留一个（同图多尺寸）
            seen_hashes = set()
            deduped = []
            for u in img_urls:
                h = re.sub(r'/(big|medium|small|thumb)\.', '/', u)
                if h in seen_hashes: continue
                seen_hashes.add(h)
                deduped.append(u)
            # manifest 按【实际 URL】判断（含变体）：切尺寸后应重新下载
            new_urls = [u for u in deduped if u not in manifest]
            if not new_urls:
                self.total_skip += len(deduped)
                continue

            save_dir = self.base_dir / self.user / sanitize(album["name"])
            save_dir.mkdir(parents=True, exist_ok=True)

            album_urls_map[album["name"]] = set(manifest) | set(new_urls)

            for i, u in enumerate(new_urls):
                all_jobs.append(((i, u), save_dir, album["name"]))

        total_jobs = len(all_jobs)
        if total_jobs == 0:
            return 0, self.total_skip

        downloaded = 0
        album_progress = {}  # album_name -> done count

        with ThreadPoolExecutor(max_workers=self.workers) as pool:
            futures = {}
            for job in all_jobs:
                idx_url, dest_dir, album_name = job
                fut = pool.submit(download_one, idx_url, dest_dir, self.min_kb)
                futures[fut] = (idx_url[1], album_name)

            for fut in as_completed(futures):
                url, album_name = futures[fut]
                ok = fut.result()
                with self._lock:
                    if ok:
                        downloaded += 1
                    album_progress[album_name] = album_progress.get(album_name, 0) + 1
                    self.total_done = downloaded
                    if self.on_progress:
                        self.on_progress(downloaded, total_jobs)

        # 保存所有 manifest
        for name, urls in album_urls_map.items():
            save_manifest(self.user, name, urls)

        return downloaded, self.total_skip

# ── 主流程 ──────────────────────────────────────────────────

def run_download(args):
    """完整下载流程"""
    user = args.user
    base_dir = Path(args.output)
    (base_dir / user).mkdir(parents=True, exist_ok=True)

    # 进度状态
    prog = load_progress(user)
    prog["status"] = "running"
    prog["started_at"] = datetime.now().isoformat()
    save_progress(user, prog)

    print(f"╔══════════════════════════════════════════╗")
    print(f"║   Yupoo 瀑布流下载器 v4.3 (HTTP直连+尺寸可选)     ║")
    print(f"╠══════════════════════════════════════════╣")
    print(f"║  用户: {user}  页数: {args.pages}  并发: {args.workers}")
    print(f"║  尺寸: {args.size}  过滤: <{args.min_size}KB")
    print(f"║  输出: {base_dir / user}")
    print(f"╚══════════════════════════════════════════╝")

    t0 = time.time()

    # ── Phase 1: 提取子相册（HTTP 直连，SSR 可靠，无需浏览器）──
    print(f"\n📋 Phase 1: 提取子相册列表...")
    all_albums = []
    for pg in range(1, args.pages + 1):
        all_albums.extend(parse_categories_http(user, pg))

    seen, unique_albums = set(), []
    for a in all_albums:
        if a["href"] not in seen:
            seen.add(a["href"]); unique_albums.append(a)

    if args.album:
        af = args.album.lower()
        unique_albums = [a for a in unique_albums if af in a["name"].lower()]

    print(f"   ✅ 共 {len(unique_albums)} 个子相册")

    if args.albums_only:
        for a in unique_albums: print(f"      {a['name']}: {a['url']}")
        return

    if args.dry_run:
        print(f"\n🔍 预览模式（不下载）:")
        for a in unique_albums: print(f"   {a['name'][:50]}")
        return

    # ── Phase 2: 提取图片 URL（HTTP SSR 首屏 + Playwright 滚动补全）──
    print(f"\n🖼️  Phase 2: 提取所有子相册图片 URL...")
    variant = _variant_for(args.size)
    print(f"   目标尺寸: {args.size} -> {variant} 变体")
    pw = pw_page = browser = None
    if not args.no_playwright:
        try:
            pw = sync_playwright().start()
            browser = pw.chromium.launch(headless=not args.visible)
            pw_page = browser.new_page()
        except Exception as e:
            pw = pw_page = browser = None
            print(f"   ⚠️ Playwright 不可用（{str(e)[:60]}），仅提取 SSR 首屏图片")
    else:
        print(f"   ℹ️ 已禁用 Playwright（--no-playwright），仅 HTTP 直连提取")

    album_tasks = []
    total_imgs = 0

    for idx, album in enumerate(unique_albums, 1):
        if _stop_event.is_set(): break
        try:
            manifest = get_manifest(user, album["name"])
            img_urls = scrape_album_http(album["url"], variant)
            if pw_page is not None:
                try:
                    extra = scroll_and_scrape_album(pw_page, album["url"], variant)
                    # 合并去重：同一图片 hash 保留 big 优先
                    by_hash = {}
                    for u in img_urls + extra:
                        m = re.match(
                            r'(https?://photo\.yupoo\.com/[a-z0-9]+/[a-f0-9]{8,})'
                            r'/(big|medium|small|thumb)\.(\w+)', u)
                        if not m:
                            continue
                        base = m.group(1)
                        rank = 0 if m.group(2) == "big" else 1
                        if base not in by_hash or rank < by_hash[base][0]:
                            by_hash[base] = (rank, u)
                    img_urls = [u for _, u in by_hash.values()]
                except Exception as e:
                    print(f"      ⚠️ Playwright 补全失败: {e}")
            new_count = len([u for u in img_urls if u not in manifest])
            total_imgs += len(img_urls)
            album_tasks.append({
                "album": album, "user": user,
                "manifest": manifest, "img_urls": img_urls,
            })
            print(f"   [{idx}/{len(unique_albums)}] {album['name'][:30]}: "
                  f"{len(img_urls)} 张 ({new_count} 新)")
        except Exception as e:
            print(f"   [{idx}/{len(unique_albums)}] {album['name'][:30]}: ❌ {e}")

    if browser is not None:
        try: browser.close()
        except Exception: pass
    if pw is not None:
        try: pw.stop()
        except Exception: pass

    # ── Phase 3: 多线程并行下载所有图片 ──────────────────────
    print(f"\n📥 Phase 3: 并行下载 {total_imgs} 张图片 ({args.workers} 线程)...")

    prog["albums_total"] = len(unique_albums)
    prog["images_total"] = total_imgs

    def progress_callback(done, total):
        prog["images_done"] = done
        prog["images_total"] = total
        if done % 50 == 0:
            save_progress(user, prog)

    downloader = ParallelDownloader(
        user, base_dir, args.workers, args.min_size, on_progress=progress_callback
    )
    new_dl, skipped = downloader.download_all(album_tasks)

    elapsed = time.time() - t0

    prog["status"] = "done"
    prog["images_done"] = new_dl
    prog["images_skip"] = skipped
    prog["albums_done"] = len(unique_albums)
    save_progress(user, prog)

    print(f"\n{'='*60}")
    print(f"✅ 全部完成！")
    print(f"   子相册: {len(unique_albums)} 个")
    print(f"   新增: {new_dl} 张 | 跳过: {skipped} 张")
    print(f"   耗时: {elapsed:.0f}s ({elapsed/60:.1f}min)")
    print(f"   目录: {base_dir / user}")
    print(f"{'='*60}")


def cmd_status(user: str):
    """查询进度"""
    p = load_progress(user)
    print(f"📊 {user} 下载进度")
    print(f"   状态:   {p['status']}")
    print(f"   子相册: {p.get('albums_done', 0)}/{p.get('albums_total', 0)}")
    print(f"   图片:   {p.get('images_done', 0)}/{p.get('images_total', 0)} "
          f"(跳过 {p.get('images_skip', 0)})")
    if p.get("started_at"):
        print(f"   开始:   {p['started_at'][:19]}")
    if p.get("updated_at"):
        print(f"   更新:   {p['updated_at'][:19]}")


def cmd_list_users():
    """列出所有用户"""
    users = set()
    for f in PROGRESS_DIR.glob("*_progress.json"):
        users.add(f.stem.replace("_progress", ""))
    for d in BASE_DIR.iterdir():
        if d.is_dir() and not d.name.startswith("."):
            users.add(d.name)
    for user in sorted(users):
        p = load_progress(user)
        print(f"  {user:<25} {p['status']:<10} "
              f"{p.get('images_done', 0)}/{p.get('images_total', 0)} 张")


def main():
    parser = argparse.ArgumentParser(description="Yupoo 瀑布流下载器 v4.2 (HTTP直连+Playwright补全)")
    sub = parser.add_subparsers(dest="cmd", help="子命令")

    # download 子命令（默认）
    p_dl = sub.add_parser("download", help="执行下载")
    p_dl.add_argument("--user", default="donlishishang")
    p_dl.add_argument("--pages", type=int, default=2)
    p_dl.add_argument("--size", choices=["thumb","medium","large"], default="large")
    p_dl.add_argument("--workers", type=int, default=8, help="并发下载线程数")
    p_dl.add_argument("--min-size", type=int, default=25, help="最小图片 KB")
    p_dl.add_argument("--output", default=str(BASE_DIR))
    p_dl.add_argument("--album", default=None, help="只下载指定相册")
    p_dl.add_argument("--albums-only", action="store_true", help="只列相册")
    p_dl.add_argument("--timeout", type=int, default=20)
    p_dl.add_argument("--retries", type=int, default=3)
    p_dl.add_argument("--dry-run", action="store_true")
    p_dl.add_argument("--visible", action="store_true")
    p_dl.add_argument("--no-playwright", action="store_true", help="禁用 Playwright，仅 HTTP 直连提取（无头/守护环境更稳定）")
    p_dl.add_argument("--daemon", action="store_true", help="后台模式(静默运行)")

    # 管理子命令
    p_st = sub.add_parser("status", help="查看下载进度")
    p_st.add_argument("--user", default="donlishishang")

    sub.add_parser("list", help="列出所有用户和进度")

    # 兼容旧调用（应用旧版二进制无子命令）：
    #   --user xx --pages 2 --size thumb → download --user xx --pages 2 --size thumb
    if len(sys.argv) > 1 and sys.argv[1] not in ("download", "status", "list"):
        sys.argv = [sys.argv[0], "download"] + sys.argv[1:]

    args = parser.parse_args()

    if args.cmd is None:
        # 兼容旧用法：直接传参数
        parser.print_help()
        return

    if args.cmd == "download":
        if args.daemon:
            # 后台模式：fork 子进程
            import subprocess as sp
            cmd = [sys.executable, __file__, "download",
                   "--user", args.user, "--pages", str(args.pages),
                   "--size", args.size, "--workers", str(args.workers),
                   "--min-size", str(args.min_size), "--output", args.output]
            if args.album: cmd += ["--album", args.album]
            if args.albums_only: cmd.append("--albums-only")
            if args.dry_run: cmd.append("--dry-run")
            proc = sp.Popen(cmd, stdout=open(
                str(PROGRESS_DIR / f"{args.user}_daemon.log"), "a"),
                stderr=sp.STDOUT)
            print(f"🚀 后台下载已启动 (PID: {proc.pid})")
            print(f"   查看进度: python3 {__file__} status --user {args.user}")
            print(f"   日志:     {PROGRESS_DIR}/{args.user}_daemon.log")
        else:
            run_download(args)
    elif args.cmd == "status":
        cmd_status(args.user)
    elif args.cmd == "list":
        cmd_list_users()


if __name__ == "__main__":
    main()