#!/usr/bin/env python3
"""
Yupoo 批量导入下载驱动 v1.0
============================
从 1总相册.xlsx 导入店铺/相册地址，逐用户调用 yupoo_cascade_download.py 下载。

支持：
  --xlsx PATH     Excel 文件路径（默认 /Users/ootd/鞋款/1总相册.xlsx）
  --limit N       只处理前 N 个用户（试跑用）
  --users a,b     只处理指定用户（逗号分隔）
  --skip-existing 跳过已在 ~/Pictures/Yupoo/ 下有目录的用户
  --resume        从 results.jsonl 恢复，跳过已成功用户
  --pages N       每个用户的分类页数（默认 3）
  --size SIZE     large|medium|thumb（默认 large）
  --workers N     cascade 下载线程数（默认 8）
  --log-dir DIR   日志目录（默认 ~/Pictures/Yupoo/.batch）

用法：
  python3 yupoo_batch_import.py --limit 3                # 试跑前 3 个
  python3 yupoo_batch_import.py --users aa-fuxiang      # 只跑指定用户
  python3 yupoo_batch_import.py --resume                 # 续跑未完成的
  nohup python3 yupoo_batch_import.py > ~/Pictures/Yupoo/.batch/batch.log 2>&1 &
"""

from __future__ import annotations
import os, sys, re, json, time, argparse, subprocess
from pathlib import Path
from datetime import datetime

BASE_DIR     = Path.home() / "Pictures" / "Yupoo"
BATCH_DIR    = Path(__file__).resolve().parent / ".batch"   # 日志/结果放在工作区内（沙箱外路径不可写）
DEFAULT_CASCADE = Path(__file__).resolve().parent / "yupoo_cascade_download.py"
DEFAULT_XLSX = Path("/Users/ootd/鞋款/1总相册.xlsx")
CASCADE      = Path(__file__).resolve().parent / "yupoo_cascade_download.py"
ANNOTATE     = Path(__file__).resolve().parent / "annotate_album_urls.py"

BATCH_DIR.mkdir(parents=True, exist_ok=True)


def parse_xlsx(path: Path) -> list[dict]:
    """解析 Excel：提取 (工厂名, 用户名, 原始URL)。返回按出现顺序去重后的列表。"""
    import openpyxl
    wb = openpyxl.load_workbook(path, read_only=True)
    ws = wb[wb.sheetnames[0]]
    out, seen = [], set()
    for row in ws.iter_rows(values_only=True):
        if len(row) < 3:
            continue
        name, url = row[1], row[2]
        if not name or not url:
            continue
        name, url = str(name).strip(), str(url).strip()
        user = extract_user(url)
        if not user or user in seen:
            continue
        seen.add(user)
        out.append({"name": name, "user": user, "url": url})
    return out


def extract_user(url: str) -> str | None:
    """从各种 Yupoo 地址格式提取用户名"""
    u = (url or "").strip()
    m = re.search(r'([a-z0-9]+)\.x\.yupoo\.com', u)
    if m:
        return m.group(1)
    m = re.search(r'x\.yupoo\.com/photos/([a-z0-9]+)', u)
    if m:
        return m.group(1)
    m = re.search(r'([a-z0-9]+)\.v\.yupoo\.com', u)
    if m:
        return m.group(1)
    m = re.search(r'photo\.yupoo\.com/([a-z0-9]+)', u)
    if m:
        return m.group(1)
    return None


def results_path() -> Path:
    return BATCH_DIR / "results.jsonl"


def load_results() -> dict:
    """已记录结果: user -> {status, images_new, ...}"""
    res = {}
    p = results_path()
    if p.exists():
        for line in p.read_text().splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                d = json.loads(line)
                res[d["user"]] = d
            except Exception:
                continue
    return res


def save_result(d: dict):
    with open(results_path(), "a") as f:
        f.write(json.dumps(d, ensure_ascii=False) + "\n")


def has_local_dir(user: str, output: Path) -> bool:
    return (output / user).is_dir()


def run_one(user: str, args, name: str = "") -> dict:
    """对单个用户跑 cascade 下载，返回结果 dict"""
    t0 = time.time()
    log = BATCH_DIR / f"{user}.log"
    cmd = [sys.executable, str(args.cascade), "download",
           "--user", user,
           "--pages", str(args.pages),
           "--size", args.size,
           "--workers", str(args.workers),
           "--output", str(args.output)]
    if args.no_playwright:
        cmd.append("--no-playwright")
    label = f"{name[:20]} ({user})" if name else user
    print(f"\n▶ [{datetime.now():%H:%M:%S}] 开始 {label} ...", flush=True)
    try:
        with open(log, "w") as lf:
            proc = subprocess.run(cmd, stdout=lf, stderr=subprocess.STDOUT, timeout=args.timeout)
        status = "ok" if proc.returncode == 0 else "error"
    except subprocess.TimeoutExpired:
        status = "timeout"
    except Exception as e:
        status = f"exception:{type(e).__name__}"

    # 从日志提取统计
    text = log.read_text() if log.exists() else ""
    m_new = re.search(r'新增:\s*(\d+)', text)
    m_skip = re.search(r'跳过:\s*(\d+)', text)
    m_albums = re.search(r'子相册:\s*(\d+)', text)
    m_total = re.search(r'并行下载\s*(\d+)\s*张', text)
    elapsed = time.time() - t0
    result = {
        "user": user, "name": name, "status": status,
        "images_new": int(m_new.group(1)) if m_new else 0,
        "images_skip": int(m_skip.group(1)) if m_skip else 0,
        "albums": int(m_albums.group(1)) if m_albums else 0,
        "images_total": int(m_total.group(1)) if m_total else 0,
        "elapsed_s": round(elapsed, 1),
        "at": datetime.now().isoformat(timespec="seconds"),
    }
    save_result(result)
    # 下载成功后自动标注相册来源网址（kMDItemWhereFroms）
    if status == "ok" and args.annotate:
        try:
            ann = subprocess.run(
                [sys.executable, str(args.annotate), "--user", user],
                capture_output=True, text=True, timeout=180)
            with open(BATCH_DIR / f"{user}.annotate.log", "w") as af:
                af.write(ann.stdout + ann.stderr)
        except Exception as e:
            print(f"   ⚠️ 标注失败: {e}", flush=True)
    tail = text.strip().splitlines()[-1] if text.strip() else "(无输出)"
    print(f"✓ [{datetime.now():%H:%M:%S}] {label}: {result['images_new']} 新 / "
          f"{result['images_skip']} 跳过 / {result['albums']} 相册 "
          f"({result['elapsed_s']:.0f}s) [{status}]")
    return result


def main():
    ap = argparse.ArgumentParser(description="Yupoo 批量导入下载驱动")
    ap.add_argument("--xlsx", type=Path, default=DEFAULT_XLSX)
    ap.add_argument("--cascade", type=Path, default=DEFAULT_CASCADE, help="cascade 脚本路径（测试副本可指向工作区内）")
    ap.add_argument("--annotate", type=Path, default=ANNOTATE, help="标注脚本路径（默认同目录 annotate_album_urls.py）")
    ap.add_argument("--output", type=Path, default=BASE_DIR, help="下载输出目录（默认 ~/Pictures/Yupoo）")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--users", default="")
    ap.add_argument("--skip-existing", action="store_true")
    ap.add_argument("--resume", action="store_true")
    ap.add_argument("--pages", type=int, default=3)
    ap.add_argument("--size", default="large")
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--timeout", type=int, default=1800, help="单用户超时秒数")
    ap.add_argument("--no-playwright", action="store_true", help="禁用 Playwright，仅 HTTP 直连提取")
    args = ap.parse_args()

    if not args.xlsx.exists():
        print(f"❌ Excel 不存在: {args.xlsx}")
        sys.exit(1)

    print(f"📖 解析 {args.xlsx} ...")
    albums = parse_xlsx(args.xlsx)
    print(f"   ✅ 有效用户 {len(albums)} 个")

    if args.users:
        want = {u.strip() for u in args.users.split(",") if u.strip()}
        albums = [a for a in albums if a["user"] in want]
        print(f"   指定用户 {len(albums)} 个")

    if args.limit:
        albums = albums[: args.limit]
        print(f"   限制前 {args.limit} 个")

    results = load_results()
    queue = []
    for a in albums:
        u = a["user"]
        prev = results.get(u)
        if args.resume and prev and prev.get("status") == "ok":
            print(f"   跳过（已成功）: {u}")
            continue
        if args.skip_existing and has_local_dir(u, args.output):
            print(f"   跳过（已有目录）: {u}")
            continue
        queue.append(a)

    print(f"\n🚀 待处理: {len(queue)} 个用户")
    if not queue:
        print("  队列为空，结束。")
        return

    t_start = time.time()
    stats = {"ok": 0, "error": 0, "timeout": 0}
    total_new = 0
    for i, a in enumerate(queue, 1):
        print(f"\n{'='*56}\n[{i}/{len(queue)}]", flush=True)
        r = run_one(a["user"], args, name=a["name"])
        stats[r["status"] if r["status"] in stats else "error"] += 1
        total_new += r["images_new"]

    elapsed = (time.time() - t_start) / 60
    print(f"\n{'='*56}")
    print(f"✅ 批量完成: 成功 {stats['ok']} | 失败 {stats['error']} | 超时 {stats['timeout']}")
    print(f"   新增图片: {total_new} 张 | 总耗时 {elapsed:.1f} 分钟")
    print(f"   结果: {results_path()}")
    print(f"   单个用户日志: {BATCH_DIR}/<user>.log")
    print(f"   续跑: python3 {sys.argv[0]} --resume")


if __name__ == "__main__":
    main()
