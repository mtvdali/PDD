#!/usr/bin/env python3
"""
yupoo_photos_sync.py — Yupoo 图片自动增量导入 Photos（守护进程）v2 批量版
=====================================================================
v2 改进：每个相册用 photoscript 批量导入（一次 AppleScript 调用导入
整个相册目录），替代 osxphotos 逐文件调用，导入速度预计提升 3-5 倍。
失败时自动回退 osxphotos import（--skip-dups）。

相册命名规则：
  - 顶层相册目录（aa-fuxiang__*）→ 去掉 aa-fuxiang__ 前缀
  - 用户文件夹 → "用户__子目录名"

增量策略：
  - 目录 mtime 距今 <120s → 下载中，记录基线等稳定
  - 稳定目录 → 批量导入新增/变化文件
  - 已导入记录写入 state 文件，重启续传不重复

用法:
  python3 yupoo_photos_sync.py start / stop / status / once
"""
import argparse, json, os, subprocess, sys, time
from datetime import datetime
from pathlib import Path

BASE = Path(os.environ.get("YUPOO_PHOTOS_BASE", str(Path.home() / "Pictures" / "Yupoo")))
SCRIPT_DIR = Path(__file__).resolve().parent
STATE_FILE = Path(os.environ.get("YUPOO_PHOTOS_STATE", str(SCRIPT_DIR / ".photos_sync_state.json")))
LOG_FILE = Path(os.environ.get("YUPOO_PHOTOS_LOG", str(SCRIPT_DIR / ".photos_sync.log")))
PID_FILE = Path(os.environ.get("YUPOO_PHOTOS_PID", str(SCRIPT_DIR / ".photos_sync.pid")))
PREFIX = "aa-fuxiang__"
IMG_SUFFIX = {".jpg", ".jpeg", ".png", ".webp"}
SCAN_INTERVAL = 60
STABLE_AGE = 120
MAX_RETRY = 3
OSXPHOTOS = "/Users/ootd/.pyenv/shims/osxphotos" \
    if Path("/Users/ootd/.pyenv/shims/osxphotos").exists() else "osxphotos"


def log(msg: str):
    line = f"[{datetime.now():%H:%M:%S}] {msg}"
    print(line, flush=True)
    with open(LOG_FILE, "a") as f:
        f.write(line + "\n")


def now_str() -> str:
    return datetime.now().isoformat(timespec="seconds")


def has_images(d: Path) -> bool:
    try:
        return any(p.is_file() and p.suffix.lower() in IMG_SUFFIX for p in d.iterdir())
    except OSError:
        return False


def album_name_for(d: Path) -> str:
    n = d.name
    return n[len(PREFIX):] if n.startswith(PREFIX) else n


def collect_files(d: Path) -> dict[str, list]:
    files = {}
    try:
        for p in d.iterdir():
            if p.is_file() and p.suffix.lower() in IMG_SUFFIX:
                st = p.stat()
                files[p.name] = [st.st_size, st.st_mtime]
    except OSError:
        pass
    return files


def dir_mtime(d: Path) -> float:
    try:
        return d.stat().st_mtime
    except OSError:
        return 0.0


def scan_albums() -> dict[str, dict]:
    albums: dict[str, dict] = {}
    if not BASE.is_dir():
        return albums
    for d in sorted(BASE.iterdir()):
        if not d.is_dir() or d.name.startswith("."):
            continue
        if has_images(d):
            albums[str(d)] = {"album": album_name_for(d), "files": collect_files(d)}
        else:
            for sub in sorted(d.iterdir()):
                if sub.is_dir() and not sub.name.startswith(".") and has_images(sub):
                    albums[str(sub)] = {
                        "album": f"{d.name}__{album_name_for(sub)}",
                        "files": collect_files(sub),
                    }
    return albums


def import_batch_photoscript(files: list[Path], album: str) -> tuple[bool, str]:
    """用 photoscript 批量导入（一次 AppleScript 调用）。成功返回 (True, 摘要)。"""
    try:
        from photoscript import PhotosLibrary
        pl = PhotosLibrary()
        album_obj = None
        try:
            album_obj = pl.album(album)
        except Exception:
            album_obj = None
        if album_obj is None:
            try:
                album_obj = pl.create_album(album)
            except Exception as e:
                return False, f"创建相册失败: {e}"
        photos = pl.import_photos([str(f) for f in files], album=album_obj,
                                  skip_duplicate_check=True)
        return True, f"{len(photos)} 张"
    except Exception as e:
        return False, str(e)[:150]


def import_osxphotos(files: list[Path], album: str) -> tuple[bool, str]:
    """回退方案：osxphotos import（每文件一次 AppleScript，慢但稳）"""
    cmd = [OSXPHOTOS, "import", *[str(f) for f in files], "--album", album, "--skip-dups"]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=900)
    except subprocess.TimeoutExpired:
        return False, "osxphotos 超时"
    if r.returncode == 0:
        return True, "osxphotos OK"
    err = (r.stderr or r.stdout).strip().splitlines()
    return False, (err[-1][:150] if err else f"exit={r.returncode}")


def import_files(files: list[Path], album: str) -> tuple[bool, str]:
    """优先批量（photoscript），失败回退 osxphotos"""
    ok, msg = import_batch_photoscript(files, album)
    if ok:
        return True, f"批量 {msg}"
    return import_osxphotos(files, album)


def scan_once(state: dict) -> dict:
    now = time.time()
    albums = scan_albums()
    st = state.setdefault("albums", {})
    seen = set()
    imported = failed = 0

    for album_dir, meta in albums.items():
        seen.add(album_dir)
        files = meta["files"]
        album = meta["album"]
        m = dir_mtime(Path(album_dir))
        prev = st.get(album_dir, {})
        prev_files = prev.get("files", {})
        prev_mtime = prev.get("mtime")
        retry = prev.get("retry", 0)

        if now - m < STABLE_AGE:
            st[album_dir] = {"album": album, "files": files, "mtime": m,
                             "updated": now_str()}
            continue

        if not prev_files and prev_mtime is None:
            targets = list(files.keys())
        elif prev_mtime == m:
            new_names = [n for n in files if n not in prev_files]
            changed = [n for n in prev_files
                       if n in files and files[n] != prev_files[n]]
            targets = new_names + changed
            if not targets:
                st[album_dir] = {"album": album, "files": files, "mtime": m,
                                 "updated": now_str()}
                continue
        else:
            st[album_dir] = {"album": album, "files": files, "mtime": m,
                             "updated": now_str()}
            continue

        if retry >= MAX_RETRY:
            st[album_dir] = {"album": album, "files": files, "mtime": m,
                             "updated": now_str(), "failed": True}
            log(f"⚠️ {album}: 连续 {MAX_RETRY} 轮失败，放弃本批（{len(files)} 文件）")
            continue

        paths = [Path(album_dir) / n for n in sorted(targets)]
        ok, summary = import_files(paths, album)
        if ok:
            imported += len(targets)
            log(f"✅ {album}: {len(targets)} 张 ({summary})")
            st[album_dir] = {"album": album, "files": files, "mtime": m,
                             "updated": now_str()}
        else:
            failed += 1
            log(f"⚠️ {album}: 导入失败 ({summary}) 重试 {retry+1}/{MAX_RETRY}")
            st[album_dir] = {"album": album, "files": prev_files, "mtime": m,
                             "updated": now_str(), "retry": retry + 1}

    for k in [k for k in st if k not in seen]:
        del st[k]

    state["initialized"] = True
    state["last_scan"] = now_str()
    state["last_result"] = {"imported": imported, "failed": failed,
                            "time": now_str()}
    return state


def run_once():
    state = json.loads(STATE_FILE.read_text()) if STATE_FILE.exists() else {"albums": {}}
    state = scan_once(state)
    STATE_FILE.write_text(json.dumps(state, ensure_ascii=False, indent=1))
    n_albums = len(state.get("albums", {}))
    r = state.get("last_result", {})
    log(f"扫描完成：{n_albums} 个相册目录 | 本轮导入 {r.get('imported', 0)} 张，失败 {r.get('failed', 0)}")


def daemon_loop():
    log(f"🔄 Yupoo→Photos 同步守护启动（v2 批量版，间隔 {SCAN_INTERVAL}s）")
    while True:
        try:
            run_once()
        except Exception as e:
            log(f"❌ 扫描异常: {e}")
        time.sleep(SCAN_INTERVAL)


def cmd_start():
    if PID_FILE.exists():
        try:
            pid = int(PID_FILE.read_text().strip())
            os.kill(pid, 0)
            log(f"⚠️ 已在运行 (PID {pid})，无需重复启动")
            return
        except (ProcessLookupError, ValueError):
            pass
    with open(LOG_FILE, "a") as logf:
        p = subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()), "daemon"],
            stdin=subprocess.DEVNULL, stdout=logf, stderr=logf,
            start_new_session=True, close_fds=True,
        )
    PID_FILE.write_text(str(p.pid))
    log(f"✅ 已后台启动 (PID {p.pid})，日志: {LOG_FILE}")


def cmd_stop():
    if not PID_FILE.exists():
        log("未在运行")
        return
    pid = int(PID_FILE.read_text().strip())
    try:
        os.kill(pid, 15)
        log(f"⏹️ 已发送停止信号 (PID {pid})")
    except ProcessLookupError:
        log("进程已不在")
    PID_FILE.unlink(missing_ok=True)


def cmd_status():
    running = False
    if PID_FILE.exists():
        try:
            pid = int(PID_FILE.read_text().strip())
            os.kill(pid, 0)
            running = True
        except (ProcessLookupError, ValueError, PermissionError):
            running = False
    if running:
        print(f"运行状态: 🟢 运行中 (PID {PID_FILE.read_text().strip()})")
    else:
        print("运行状态: ⚪ 未运行")
    if STATE_FILE.exists():
        st = json.loads(STATE_FILE.read_text())
        print(f"已跟踪相册目录: {len(st.get('albums', {}))} 个")
        print(f"最后扫描: {st.get('last_scan', '-')}")
        print(f"最后结果: {st.get('last_result', '-')}")
    if LOG_FILE.exists():
        print("--- 日志尾部 ---")
        print("\n".join(LOG_FILE.read_text().splitlines()[-8:]))


def main():
    parser = argparse.ArgumentParser(description="Yupoo 图片自动增量导入 Photos 守护进程")
    parser.add_argument("cmd", choices=["start", "stop", "status", "once", "daemon"])
    args = parser.parse_args()
    if args.cmd == "start":
        cmd_start()
    elif args.cmd == "stop":
        cmd_stop()
    elif args.cmd == "status":
        cmd_status()
    elif args.cmd == "once":
        run_once()
    elif args.cmd == "daemon":
        daemon_loop()


if __name__ == "__main__":
    main()
