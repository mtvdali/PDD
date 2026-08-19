#!/usr/bin/env python3
"""
annotate_album_urls.py — 给 Yupoo 相册文件夹标注来源网址
=====================================================================
给 ~/Pictures/Yupoo/ 下的相册文件夹写入 Spotlight 元数据
kMDItemWhereFroms（binary plist），使 Finder「简介 → 更多信息」显示
「来源」= 相册页网址 + 用户主页网址。

数据来源：
  1. 抓取每个用户的相册列表页（{user}.x.yupoo.com/categories）拿到
     相册名 → 相册页 URL 映射，缓存到 ~/image_app/.album_urls.json
  2. 已缓存的用户直接使用，不重复抓取（--refresh 强制重抓）

用法:
  python3 annotate_album_urls.py --user aa-fuxiang     # 只处理指定用户
  python3 annotate_album_urls.py                       # 处理所有已下载用户
  python3 annotate_album_urls.py --dry-run             # 只预览将标注的相册
  python3 annotate_album_urls.py --refresh             # 强制重抓 URL 映射
"""
import argparse, ctypes, json, re, sys, time
from pathlib import Path

BASE = Path.home() / "Pictures" / "Yupoo"
CACHE = Path(__file__).resolve().parent / ".album_urls.json"
PREFIX = "aa-fuxiang__"
IMG_SUFFIX = {".jpg", ".jpeg", ".png", ".webp"}

try:
    import requests
except ImportError:
    print("❌ 缺少 requests: pip3 install requests")
    sys.exit(1)

UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
      "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")


def sanitize(name: str, max_len: int = 180) -> str:
    name = re.sub(r'[<>:"/\\|?*\0]', '', name)
    name = ' '.join(name.split())
    return name[:max_len].strip('. ') or f"album_{int(time.time())}"


def fetch_album_urls(user: str, max_pages: int = 5) -> dict[str, str]:
    """抓 {user}.x.yupoo.com/categories 各页（每页约 120 个），返回
    {sanitize(相册名): 相册URL}，直到某页无新相册为止。
    """
    found: dict[str, str] = {}
    for pg in range(1, max_pages + 1):
        url = f"https://{user}.x.yupoo.com/categories"
        if pg > 1:
            url += f"?page={pg}"
        try:
            resp = requests.get(url, timeout=20, headers={
                "User-Agent": UA,
                "Referer": "https://x.yupoo.com/",
                "Accept-Language": "zh-CN,zh;q=0.9",
            })
            if resp.status_code != 200:
                print(f"   ⚠️ {user} 第{pg}页 HTTP {resp.status_code}")
                break
            before = len(found)
            html = resp.text
            for m in re.finditer(
                    r'<a\s+class="album__main"\s+title="([^"]*)"\s+href="(/albums/[0-9]+)[^"]*"',
                    html):
                name = sanitize(m.group(1))
                if not name:
                    continue
                href = m.group(2).split('?')[0]
                found.setdefault(name, f"https://{user}.x.yupoo.com{href}")
            added = len(found) - before
            print(f"   第{pg}页 +{added} 个（累计 {len(found)}）")
            if added == 0:
                break  # 没有新相册 → 到底了
            time.sleep(1)  # 避免风控
        except Exception as e:
            print(f"   ⚠️ {user} 第{pg}页抓取失败: {e}")
            break
    if len(found) < 5:
        print(f"   ⚠️ {user} 只抓到 {len(found)} 个相册（可能被风控/页面异常），跳过缓存")
        return {}
    return found


def set_wherefroms(path: str, urls: list[str]) -> bool:
    """写入 kMDItemWhereFroms（binary plist）到目录"""
    import plistlib
    try:
        val = plistlib.dumps(urls, fmt=plistlib.FMT_BINARY)
        libc = ctypes.CDLL('/usr/lib/libc.dylib')
        r = libc.setxattr(path.encode(), b'com.apple.metadata:kMDItemWhereFroms',
                          ctypes.create_string_buffer(val), len(val), 0, 0)
        return r == 0
    except Exception:
        return False


def has_images(d: Path) -> bool:
    try:
        return any(p.is_file() and p.suffix.lower() in IMG_SUFFIX for p in d.iterdir())
    except OSError:
        return False


def strip_prefix(name: str) -> str:
    return name[len(PREFIX):] if name.startswith(PREFIX) else name


def list_albums() -> list[tuple[str, str, Path]]:
    """返回 [(user, album_name, dir_path), ...]"""
    out = []
    for d in sorted(BASE.iterdir()):
        if not d.is_dir() or d.name.startswith("."):
            continue
        if has_images(d):
            # 顶层相册目录（aa-fuxiang__*）→ user 取前缀
            user = d.name.split("__")[0] if "__" in d.name else d.name
            out.append((user, strip_prefix(d.name), d))
        else:
            for sub in sorted(d.iterdir()):
                if sub.is_dir() and not sub.name.startswith(".") and has_images(sub):
                    out.append((d.name, sub.name, sub))
    return out


def main():
    parser = argparse.ArgumentParser(description="标注 Yupoo 相册文件夹来源网址")
    parser.add_argument("--user", default=None, help="只处理指定用户")
    parser.add_argument("--dry-run", action="store_true", help="只预览不写入")
    parser.add_argument("--refresh", action="store_true", help="强制重新抓取 URL 映射")
    args = parser.parse_args()

    cache: dict = {}
    if CACHE.exists() and not args.refresh:
        try:
            cache = json.loads(CACHE.read_text())
        except Exception:
            cache = {}

    albums = list_albums()
    users = sorted({u for u, _, _ in albums})
    if args.user:
        users = [u for u in users if u == args.user]
        if not users:
            print(f"❌ 未找到用户 {args.user}")
            sys.exit(1)

    ok = miss = 0
    for user in users:
        if user not in cache:
            print(f"🌐 抓取 {user} 的相册列表 ...")
            cache[user] = fetch_album_urls(user)
            CACHE.write_text(json.dumps(cache, ensure_ascii=False, indent=1))
        mapping = cache.get(user, {})
        for album_user, album_name, d in albums:
            if album_user != user:
                continue
            album_url = mapping.get(sanitize(album_name))
            if not album_url:
                print(f"   ⚠️ 未找到相册 URL: {album_user}/{album_name}")
                miss += 1
                continue
            # Yupoo 相册页必须带参数才能访问（否则 404）
            if "?" not in album_url:
                album_url += "?uid=1&isSubCate=false&referrercate="
            urls = [album_url, f"https://{user}.x.yupoo.com"]
            if args.dry_run:
                print(f"   📝 {album_user}/{album_name} -> {album_url}")
                ok += 1
                continue
            if set_wherefroms(str(d), urls):
                ok += 1
            else:
                print(f"   ❌ 写入失败: {album_user}/{album_name}")
                miss += 1

    print(f"\n完成: 标注 {ok} 个相册 | 未找到 {miss} 个")
    if not args.dry_run:
        print("（Finder 可能需要几秒刷新，或按 Cmd+Option+P 刷新视图）")


if __name__ == "__main__":
    main()
