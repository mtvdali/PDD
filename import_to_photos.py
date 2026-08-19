#!/usr/bin/env python3
"""
import_to_photos.py — 把恢复的图片导入 macOS「照片」App，按相册分类
=====================================================================
遍历 ~/Pictures/Yupoo/ 下的相册目录，每个目录导入 Photos 并创建同名相册。

⚠️  必须在【正常终端】运行（不要在 CodeWhale 沙箱内跑）。
    首次运行会弹出系统授权，需点「允许」访问照片库。

依赖:
  pip3 install osxphotos        # 导入主体
  （applescript 库由 osxphotos 自动装上，用于预检授权）

用法:
  python3 import_to_photos.py --dry-run     # 预览，不导入
  python3 import_to_photos.py               # 正式导入（跳过已成功相册）
  python3 import_to_photos.py --force       # 全部相册重新导入
  python3 import_to_photos.py --dir ~/Pictures/Yupoo/linxinyong0421
                                           # 导入用户文件夹（每个子目录一个相册）
  python3 import_to_photos.py --dir ~/Pictures/Yupoo/linxinyong0421 \
        --with-urls --prefix-user          # 网址写入描述 + 相簿名带 user 前缀（推荐）

--prefix-user: 相簿名 = user__相册名，不同店铺的同名相册自动区分，
              网址按用户精确匹配（不再有跨用户冲突）。
"""
import argparse, json, subprocess, sys, time
from datetime import datetime
from pathlib import Path

ALBUMS_DIR = Path.home() / "Pictures" / "Yupoo"
PREFIX = "aa-fuxiang__"
STATE_FILE = Path(__file__).resolve().parent / ".import_state.json"
URL_MAP_FILE = Path(__file__).resolve().parent / ".batch" / "album_urls.json"
IMG_SUFFIX = {".jpg", ".jpeg", ".png", ".webp"}
PHOTOS_CHECK_TIMEOUT = 90  # 秒；探活 Photos.app 的 AppleScript 超时


def _find_url_map() -> Path:
    """定位 album_urls.json（兼容 mac_new/ 与顶层两种位置）"""
    base = Path(__file__).resolve().parent
    candidates = [
        base / "mac_new" / ".batch" / "album_urls.json",
        base / ".batch" / "album_urls.json",
    ]
    return next((c for c in candidates if c.exists()), candidates[0])


def load_url_map() -> dict:
    """加载 album_urls.json，返回 {user: {相册名: 网址}}（保留用户维度，不再合并）"""
    p = _find_url_map()
    if not p.exists():
        return {}
    try:
        return json.loads(p.read_text())
    except Exception:
        return {}


def find_url(url_map: dict, user: str | None, album_name: str) -> str | None:
    """按用户精确找网址；无 user 时回退全局匹配（兼容旧相簿）。"""
    if user and user in url_map:
        m = url_map[user]
        if album_name in m:
            return m[album_name].split("?")[0]
        key = album_name.replace(" ", "")
        for n, u in m.items():
            if n.replace(" ", "") == key:
                return u.split("?")[0]
    # 回退：全局匹配
    for albums in url_map.values():
        if album_name in albums:
            return albums[album_name].split("?")[0]
        key = album_name.replace(" ", "")
        for n, u in albums.items():
            if n.replace(" ", "") == key:
                return u.split("?")[0]
    return None


def count_images(d: Path) -> int:
    return sum(1 for p in d.iterdir()
               if p.is_file() and p.suffix.lower() in IMG_SUFFIX)


def collect_albums(base: Path = ALBUMS_DIR, prefix_user: bool = False) -> list[tuple[str, Path, int, str | None]]:
    """扫描相册目录，返回 [(album_name, dir_path, img_count, user), ...]

    base 为顶层相册目录时，每个含图片的子目录是一个相册；
    base 为用户文件夹时（--dir），该文件夹下的每个子目录是一个相册。
    prefix_user=True 时相簿名带 user 前缀（user__相册名），自动区分同名相册。
    """
    result = []
    for d in sorted(base.iterdir()):
        if not d.is_dir() or d.name.startswith("."):
            continue
        n = count_images(d)
        if n == 0:
            continue
        if prefix_user:
            if "__" in d.name:
                # 扁平结构 user__album：保留原名（已带前缀）
                user = d.name.split("__", 1)[0]
                name = d.name
            else:
                # 两级结构（--dir 模式）：相簿名 = <用户目录名>__<子目录名>
                user = base.name
                name = f"{user}__{d.name}"
        else:
            user = None
            name = d.name[len(PREFIX):] if d.name.startswith(PREFIX) else d.name
        result.append((name, d, n, user))
    return result


def load_state() -> dict:
    if STATE_FILE.exists():
        try:
            return json.loads(STATE_FILE.read_text())
        except Exception:
            pass
    return {"albums": {}}


def save_state(state: dict):
    STATE_FILE.write_text(json.dumps(state, ensure_ascii=False, indent=2))


def photos_accessible(timeout: int = PHOTOS_CHECK_TIMEOUT) -> tuple[bool, str]:
    """用 photoscript 同款通路（NSAppleScript）探活 Photos.app。

    若 python3.11 尚未被授权控制 Photos，macOS 会弹「自动化」授权框，
    本探活会带着 timeout，弹窗一直没人点也会在 timeout 后返回失败。
    """
    try:
        import applescript
    except ImportError:
        return True, "(未安装 applescript 库，跳过预检)"
    script = (
        f'tell application "Photos" to launch\n'
        f'with timeout of {timeout} seconds\n'
        f'\ttell application "Photos" to get count of media items\n'
        f'end timeout'
    )
    t0 = time.time()
    try:
        r = applescript.AppleScript(script).run()
        return True, f"Photos 可访问，媒体数={r}（用时{int(time.time()-t0)}s）"
    except Exception as e:
        return False, f"{e}"


def main():
    parser = argparse.ArgumentParser(description="导入图片到 macOS 照片 App（按相册分类）")
    parser.add_argument("--dry-run", action="store_true", help="只预览，不导入")
    parser.add_argument("--force", action="store_true", help="全部相册重新导入，忽略已成功记录")
    parser.add_argument("--dir", default=None,
                        help="导入该目录下的每个子目录（每个子目录一个相册），默认扫描 ~/Pictures/Yupoo/ 顶层")
    parser.add_argument("--with-urls", action="store_true",
                        help="导入时把 Yupoo 相册网址写入照片描述（需先运行 extract_album_urls.py）")
    parser.add_argument("--prefix-user", action="store_true",
                        help="相簿名带 user 前缀（user__相册名），自动区分不同店铺的同名相册")
    args = parser.parse_args()

    url_map = load_url_map() if args.with_urls else {}
    if args.with_urls:
        n_users = len(url_map)
        print(f"   ℹ️ 已加载相册网址映射 {n_users} 个用户" if url_map
              else "   ⚠️ 未找到 album_urls.json，请先运行 extract_album_urls.py（--with-urls 将无效）")
    if args.prefix_user:
        print("   ℹ️ 相簿命名: user__相册名（自动区分同名相册）")

    base = Path(args.dir) if args.dir else ALBUMS_DIR
    if not base.is_dir():
        print(f"❌ 目录不存在: {base}")
        sys.exit(1)
    albums = collect_albums(base, prefix_user=args.prefix_user)
    total = sum(n for _, _, n, _ in albums)
    print(f"📋 待导入: {len(albums)} 个相册，约 {total} 张图片\n")

    if args.dry_run:
        for name, _, n, user in albums:
            extra = f" [user={user}]" if args.prefix_user else ""
            print(f"   📁 {name}: {n} 张{extra}")
        return

    if not Path("/Users/ootd/.pyenv/shims/osxphotos").exists() and \
       subprocess.run(["which", "osxphotos"], capture_output=True).returncode != 0:
        print("❌ 缺少 osxphotos，请先安装: pip3 install osxphotos")
        sys.exit(1)

    # ── 预检：Photos 能否通过 AppleScript 访问（授权是否到位）──
    print("🔍 检查 Photos 访问授权 ...")
    ok, msg = photos_accessible()
    print(f"   {'✅' if ok else '⚠️'} {msg}")
    if not ok:
        print("\n❌ Photos 无法通过 AppleScript 访问，通常是「自动化」授权未完成：")
        print("   1) 屏幕若弹出「python3.11 想要控制\"照片\"」对话框 → 点【允许】")
        print("   2) 或打开 系统设置 → 隐私与安全性 → 自动化 →")
        print("      找到 python3.11 / osascript → 勾选【照片】")
        print("   3) 重新运行本脚本\n")
        try:
            ans = input("仍要继续尝试导入吗？(y/N) ").strip().lower()
        except EOFError:
            ans = "n"
        if ans != "y":
            sys.exit(1)

    state = load_state()
    log_lines: list[str] = []

    ok_photos = ok_albums = fail_albums = skipped = 0
    for name, d, n, user in albums:
        prev = state["albums"].get(name, {})
        if not args.force and prev.get("status") == "ok":
            print(f"   ⏭️ {name} ... 已导入，跳过")
            skipped += 1
            continue

        print(f"   📥 {name} ...", end=" ", flush=True)
        t0 = time.time()
        cmd = ["osxphotos", "import", str(d), "--album", name, "--skip-dups"]
        if url_map:
            album_short = name.split("__", 1)[1] if (args.prefix_user and "__" in name) else name
            url = find_url(url_map, user, album_short)
            if url:
                cmd += ["--description", url]
                print(f"[🔗 {url}] ", end="", flush=True)
        r = subprocess.run(cmd, capture_output=True, text=True)
        elapsed = int(time.time() - t0)

        if r.returncode == 0:
            print(f"✅ {n} 张（{elapsed}s）")
            ok_photos += n
            ok_albums += 1
            state["albums"][name] = {
                "status": "ok", "photos": n, "time": datetime.now().isoformat(timespec="seconds"),
            }
        else:
            err = (r.stderr or r.stdout).strip()
            tail = "\n".join(err.splitlines()[-8:])  # 保留完整错误尾巴，不再截断
            print(f"⚠️ 失败（{elapsed}s），见日志")
            print(f"      └ {tail.splitlines()[0][:120]}")
            fail_albums += 1
            state["albums"][name] = {
                "status": "fail", "error": tail[:2000],
                "time": datetime.now().isoformat(timespec="seconds"),
            }
            log_lines.append(f"===== {name} =====")
            log_lines.append(tail)
            log_lines.append("")

        save_state(state)

    print(f"\n完成: 成功 {ok_photos} 张 / {ok_albums} 个相册 | "
          f"失败 {fail_albums} 个 | 跳过 {skipped} 个")
    if log_lines:
        log_path = Path(__file__).resolve().parent / ".import_errors.log"
        log_path.write_text("\n".join(log_lines) + "\n")
        print(f"失败详情已写入 {log_path}")


if __name__ == "__main__":
    main()
