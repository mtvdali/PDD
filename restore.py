#!/usr/bin/env python3
"""
restore.py — 基于 manifest 的断点重下脚本
==========================================
从 ~/Pictures/Yupoo/.manifests/ 读取每个相册的图片 URL，
增量下载已丢失的图片（跳过已存在文件），支持断点续传。

用法:
  python3 restore.py --dry-run          # 只生成下载计划，不下载
  python3 restore.py --size medium      # 下载 medium 尺寸（默认）
  python3 restore.py --size big         # 下载原图尺寸
  python3 restore.py --workers 8        # 并发数（默认 8）
  python3 restore.py --album "关键词"    # 只恢复匹配的相册

下载完成后，运行:
  python3 ootd.py index                 # 重建 phash/颜色特征
  python3 ootd.py clip-index            # 重建 CLIP 语义索引
"""
import os, sys, json, time, re, argparse
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor, as_completed
from urllib.parse import urlparse

MANIFEST_DIR = Path.home() / "Pictures" / "Yupoo" / ".manifests"
OUTPUT_DIR = Path.home() / "Pictures" / "Yupoo"

HEADERS = {
    "User-Agent": ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                   "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"),
    "Referer": "https://photo.yupoo.com/",
    "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
}

# 有效尺寸（Yupoo 图片 URL 的尺寸后缀）
SIZES = ("big", "medium", "small", "thumb", "large")


def load_manifests(filter_kw: str = "") -> list[tuple[str, list[str]]]:
    """扫描 manifest 目录，返回 [(album_key, [url, ...]), ...]"""
    if not MANIFEST_DIR.exists():
        print(f"❌ manifest 目录不存在: {MANIFEST_DIR}")
        return []

    result = []
    for mf in sorted(MANIFEST_DIR.glob("*.json")):
        album_key = mf.stem  # 如 aa-fuxiang_1924-1黑白36-45
        if filter_kw and filter_kw.lower() not in album_key.lower():
            continue
        try:
            urls = json.loads(mf.read_text(encoding="utf-8"))
            if isinstance(urls, list) and urls:
                result.append((album_key, urls))
        except Exception as e:
            print(f"⚠️ 跳过损坏 manifest {mf.name}: {e}")
    return result


def album_dir_name(album_key: str) -> str:
    """manifest 文件名（单下划线 user_album）→ 相册目录名（双下划线 user__album）"""
    if "__" in album_key:
        return album_key
    # 第一个下划线分隔 user 和 album name
    idx = album_key.find("_")
    if idx > 0:
        return album_key[:idx] + "__" + album_key[idx + 1:]
    return album_key


def url_hash(url: str) -> str:
    """从 URL 提取 hash：photo.yupoo.com/{user}/{hash}/{size}.jpg → hash"""
    parts = url.rstrip("/").split("/")
    return parts[-2] if len(parts) >= 2 else "unknown"


def friendly_album_name(album_key: str) -> str:
    """aa-fuxiang_1924-1黑白36-45 → 1924-1黑白36-45（去掉 user 前缀）"""
    idx = album_key.find("_")
    if idx < 0:
        return album_key
    return album_key[idx + 1:].lstrip("_")


def convert_size(url: str, size: str) -> str:
    """把 URL 尺寸后缀统一替换为指定尺寸"""
    if size == "big":
        return url
    for s in SIZES:
        url = re.sub(rf"/{s}\.jpg$", f"/{size}.jpg", url)
    return url


def build_plan(manifests, size: str) -> list[tuple[str, Path]]:
    """生成下载计划 [(url, dest_path), ...]，按 hash 去重 + 序号命名，规避文件覆盖"""
    plan = []
    skipped = 0
    for album_key, urls in manifests:
        album_dir = OUTPUT_DIR / album_dir_name(album_key)
        album_name = friendly_album_name(album_key)
        # 按 hash 去重：同一张图（同一 hash）的 big/medium/small 多尺寸 URL 只保留一个
        seen = set()
        unique = []
        for url in urls:
            h = url_hash(url)
            if h in seen:
                continue
            seen.add(h)
            unique.append(url)
        for idx, url in enumerate(unique, 1):
            dl_url = convert_size(url, size)
            dest = album_dir / f"{album_name}_{idx:02d}.jpg"
            if dest.exists() and dest.stat().st_size > 5120:
                skipped += 1
                continue
            plan.append((dl_url, dest))
    return plan, skipped


def download_one(item) -> tuple[bool, str]:
    """下载单张图片，返回 (成功?, 信息)"""
    import requests
    url, dest = item
    for attempt in range(3):
        try:
            resp = requests.get(url, headers=HEADERS, timeout=30)
            if resp.status_code == 200 and len(resp.content) > 1024:
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(resp.content)
                return True, f"{len(resp.content) // 1024}KB"
            if resp.status_code in (567, 403, 429):
                return False, f"HTTP {resp.status_code}（可能被 EdgeOne 风控拦截）"
            if attempt < 2:
                time.sleep(1 + attempt)
        except Exception as e:
            if attempt == 2:
                return False, f"{type(e).__name__}: {e}"
            time.sleep(1 + attempt)
    return False, "重试耗尽"


def main():
    parser = argparse.ArgumentParser(
        description="基于 manifest 的断点重下（恢复已丢失的图片）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--dry-run", action="store_true", help="只生成计划，不下载")
    parser.add_argument("--size", choices=SIZES, default="medium",
                        help="下载尺寸（默认 medium）")
    parser.add_argument("--workers", type=int, default=8, help="并发数（默认 8）")
    parser.add_argument("--album", default="", help="只恢复匹配关键词的相册")
    args = parser.parse_args()

    manifests = load_manifests(args.album)
    if not manifests:
        print("⚠️  没有可恢复的 manifest 记录")
        return

    plan, skipped = build_plan(manifests, args.size)
    total_urls = sum(len(u) for _, u in manifests)

    print(f"\n📋 下载计划")
    print(f"   相册数: {len(manifests)}")
    print(f"   图片 URL 总数: {total_urls}")
    print(f"   已存在（跳过）: {skipped}")
    print(f"   待下载: {len(plan)}")
    print(f"   尺寸: {args.size}\n")

    if args.dry_run:
        print("🔍 dry-run 模式，不实际下载。示例计划：")
        for url, dest in plan[:10]:
            print(f"   → {dest.relative_to(OUTPUT_DIR)}")
        if len(plan) > 10:
            print(f"   ... 还有 {len(plan) - 10} 个")
        return

    if not plan:
        print("✅ 所有图片均已存在，无需下载")
        return

    ok = fail = 0
    t0 = time.time()
    blocked = 0
    with ThreadPoolExecutor(max_workers=args.workers) as ex:
        futures = {ex.submit(download_one, item): item for item in plan}
        for i, fut in enumerate(as_completed(futures), 1):
            success, info = fut.result()
            if success:
                ok += 1
            else:
                fail += 1
                if "567" in info or "403" in info or "风控" in info:
                    blocked += 1
            if i % 50 == 0 or i == len(futures):
                elapsed = time.time() - t0
                rate = i / elapsed if elapsed > 0 else 0
                print(f"  [{i}/{len(plan)}] 成功 {ok} | 失败 {fail} | {rate:.1f} 张/秒")

    print(f"\n{'='*50}")
    print(f"✅ 完成: 成功 {ok} | 失败 {fail} | 耗时 {time.time()-t0:.1f}s")
    if blocked:
        print(f"   ⚠️  {blocked} 张被 EdgeOne 风控拦截（HTTP 567/403）")
        print(f"   建议: 换 IP / 代理后重新运行 `python3 restore.py`（断点续传）")
    print(f"\n下一步: python3 ootd.py index && python3 ootd.py clip-index")


if __name__ == "__main__":
    main()
