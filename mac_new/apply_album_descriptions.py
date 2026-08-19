#!/usr/bin/env python3
"""
apply_album_descriptions.py — 给照片 App 相簿写入 Yupoo 相册网址（描述字段）
==============================================================================
读取 .batch/album_urls.json（user → {相册名: 网址}），对照片 App 中每个相簿，
用 osxphotos batch-edit 把描述设为对应 Yupoo 网址。网址在照片「简介 → 更多信息 →
描述」中显示为可点击链接。

⚠️  必须在【正常终端】运行（不要在沙箱内跑）：batch-edit 需要写
    ~/.config/osxphotos 数据库，且首次会弹「自动化/照片库」授权。

用法:
  python3 apply_album_descriptions.py --dry-run     # 预览匹配结果，不修改
  python3 apply_album_descriptions.py               # 全部相簿补写（跳过已有描述）
  python3 apply_album_descriptions.py --force       # 覆盖已有描述
  python3 apply_album_descriptions.py --album "线灰一1(36一45)"   # 只处理指定相簿
"""
from __future__ import annotations
import sys, json, argparse, subprocess
from pathlib import Path

MAP_FILE = Path(__file__).resolve().parent / ".batch" / "album_urls.json"
ANNOTATE_MAP = Path(__file__).resolve().parent / ".album_urls.json"


def load_url_map() -> tuple[dict, dict, dict]:
    """返回 (按用户映射, 合并映射, 冲突)
    - data: {user: {相册名: 网址}}（保留用户维度，守护相簿名带用户前缀）
    - merged: {相册名: 网址}（去前缀相簿用，重名取第一个）
    合并 .batch/album_urls.json 与 .album_urls.json（后者补充前者缺失）。
    """
    data: dict[str, dict] = {}
    for f in (MAP_FILE, ANNOTATE_MAP):
        if not f.exists():
            continue
        try:
            src = json.loads(f.read_text())
        except Exception:
            continue
        for user, albums in src.items():
            data.setdefault(user, {}).update(albums)
    merged: dict[str, str] = {}
    conflicts: dict[str, list[str]] = {}
    for user, albums in data.items():
        for name, url in albums.items():
            clean = url.split("?")[0]
            if name in merged:
                conflicts.setdefault(name, []).append(user)
            else:
                merged[name] = clean
    return data, merged, conflicts


def match_url(title: str, data: dict, merged: dict) -> str | None:
    """相簿名 → 网址：优先带用户前缀匹配，回退去前缀匹配"""
    if "__" in title:
        user, name = title.split("__", 1)
        if user in data and name in data[user]:
            return data[user][name].split("?")[0]
    return merged.get(title)


def main():
    ap = argparse.ArgumentParser(description="给照片 App 相簿写入 Yupoo 相册网址")
    ap.add_argument("--dry-run", action="store_true", help="只预览，不修改")
    ap.add_argument("--force", action="store_true", help="覆盖已有描述的相簿")
    ap.add_argument("--album", default=None, help="只处理指定相簿名（可多次指定逗号分隔）")
    ap.add_argument("--map", type=Path, default=MAP_FILE)
    args = ap.parse_args()

    if not args.map.exists() and not ANNOTATE_MAP.exists():
        print(f"❌ 映射文件不存在: {args.map} / {ANNOTATE_MAP}")
        sys.exit(1)

    url_map_data, merged, conflicts = load_url_map()
    print(f"📖 映射: {len(merged)} 个相册名（{len(url_map_data)} 个用户）")

    import osxphotos
    lib = osxphotos.PhotosDB()
    albums = lib.album_info
    print(f"🖼️  照片库相簿: {len(albums)} 个")

    if args.album:
        want = {a.strip() for a in args.album.split(",") if a.strip()}
        albums = [a for a in albums if a.title in want]

    # 匹配：相簿名 → 网址（带用户前缀优先）
    matched, missing = [], []
    for a in albums:
        url = match_url(a.title, url_map_data, merged)
        if not url:
            missing.append(a.title)
            continue
        matched.append((a.title, url))

    print(f"   匹配到网址: {len(matched)} | 未匹配: {len(missing)}")
    if conflicts:
        print(f"   ℹ️ 同名相册跨用户 {len(conflicts)} 个（已由 user__ 前缀命名解决，不影响匹配）")
    if missing:
        print(f"   未匹配相簿示例: {missing[:8]}")

    if args.dry_run:
        print("\n🔍 预览（不修改）:")
        for name, url in matched[:15]:
            print(f"   📁 {name} → {url}")
        if len(matched) > 15:
            print(f"   … 共 {len(matched)} 个")
        return

    # 已有描述的相簿跳过（除非 --force）
    todo = []
    for name, url in matched:
        ph = lib.photos(albums=[name])
        has_desc = any(p.description for p in ph)
        if has_desc and not args.force:
            continue
        todo.append((name, url))

    print(f"\n📥 待写入: {len(todo)} 个相簿")
    if not todo:
        print("   全部已有描述（用 --force 覆盖）。")
        return

    env = dict(__import__("os").environ)
    env.setdefault("XDG_CONFIG_HOME", str(Path.home() / ".config"))
    ok = fail = 0
    for i, (name, url) in enumerate(todo, 1):
        cmd = ["osxphotos", "batch-edit", "--album", name, "--description", url]
        r = subprocess.run(cmd, capture_output=True, text=True, env=env)
        status = "✅" if r.returncode == 0 else f"❌ {r.stderr.splitlines()[-1][:80] if r.stderr else r.stdout.splitlines()[-1][:80]}"
        print(f"   [{i}/{len(todo)}] {status} {name} → {url}")
        if r.returncode == 0:
            ok += 1
        else:
            fail += 1

    print(f"\n完成: 成功 {ok} | 失败 {fail}")
    print("提示: 在照片 App 选中相簿中的照片 → Cmd+I 简介 → 更多信息 → 描述 即可看到链接")


if __name__ == "__main__":
    main()
