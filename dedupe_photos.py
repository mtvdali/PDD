#!/usr/bin/env python3
"""dedupe_photos.py — 清理照片库中重复导入的照片（同相簿内同源文件重复）

背景：yupoo 同步守护曾因 state 未落盘导致约 58 个相簿照片翻倍（约 421 张，
     同源文件被导入两次）。本脚本用于清理这些重复照片。

原理：
  1. osxphotos 读库查重：同一相簿内 (原始路径, 文件名) 相同的照片 = 重复导入
  2. 生成删除清单 .dedupe_plan.json
  3. --execute 时用 Swift 工具 delete_photos（PhotoKit 直连）删除多余照片
     （进"最近删除"，30 天可恢复；批量 50 张/批，失败逐张重试）

用法:
  python3 dedupe_photos.py --dry-run      # 扫描并输出清单（不删除，安全）
  python3 dedupe_photos.py --execute      # 按清单删除（需 Photos 运行 + 照片权限弹窗）

注意:
  - --execute 前务必先 --dry-run 人工确认清单
  - 删除通过 PhotoKit，照片进入"最近删除"而非彻底删除
"""
import argparse, json, subprocess, sys
from pathlib import Path

PLAN_FILE = Path(__file__).resolve().parent / ".dedupe_plan.json"


def scan_duplicates():
    """用 osxphotos 扫同相簿内同源重复照片，返回 plan。"""
    import osxphotos
    lib = osxphotos.PhotosDB()
    plan = {"albums": []}
    total_delete = 0
    checked_albums = 0
    for album in lib.album_info:
        ph = lib.photos(albums=[album.title])
        if not ph:
            continue
        checked_albums += 1
        by_key = {}
        for p in ph:
            # 同相簿内 original_filename 相同 = 同一源文件被重复导入。
            # （photoscript 重复导入时文件名保留原名，但生成不同 uuid）
            key = p.original_filename
            by_key.setdefault(key, []).append(p)
        dups = []
        for filename, ps in by_key.items():
            if len(ps) > 1:
                ps.sort(key=lambda x: x.uuid)
                for p in ps[1:]:
                    dups.append({"uuid": p.uuid, "filename": filename})
        if dups:
            plan["albums"].append({"album": album.title, "delete": dups})
            total_delete += len(dups)
    plan["summary"] = {"albums_with_dups": len(plan["albums"]),
                       "total_delete": total_delete,
                       "checked_albums": checked_albums}
    return plan


def main():
    ap = argparse.ArgumentParser(description="清理照片库中重复导入的照片")
    ap.add_argument("--dry-run", action="store_true", help="只扫描输出清单，不删除")
    ap.add_argument("--execute", action="store_true", help="按清单执行删除（需先 --dry-run 生成清单）")
    args = ap.parse_args()

    if args.execute:
        if not PLAN_FILE.exists():
            print(f"❌ 清单不存在: {PLAN_FILE}，请先运行 --dry-run")
            sys.exit(1)
        print(f"📋 读取清单: {PLAN_FILE}")
        plan = json.loads(PLAN_FILE.read_text())
        n = plan.get("summary", {}).get("total_delete", 0)
        print(f"   将删除 {n} 张重复照片（{len(plan.get('albums', []))} 个相簿）")
        if n == 0:
            print("   清单为空，无需删除")
            return
        # 执行删除：优先用编译好的 Swift 工具（delete_photos，PhotoKit 直连，
        # 批量分 50 张/批，批次失败逐张重试）。JXA 在此环境桥接残缺
        # （PHPhotoLibrary.performChangesCompletionHandler 不可访问），已弃用。
        tool = Path(__file__).resolve().parent / "delete_photos"
        if tool.exists():
            r = subprocess.run([str(tool), str(PLAN_FILE)],
                               capture_output=True, text=True, timeout=1800)
            print(r.stdout.strip() or r.stderr.strip())
            sys.exit(r.returncode)
        print("❌ 未找到 delete_photos 工具，请先编译: swiftc -O -framework Photos -framework Foundation delete_photos.swift -o delete_photos")
        sys.exit(1)

    # --dry-run（默认）
    print("🔍 扫描照片库重复照片…（Photos 可保持运行，只读）")
    plan = scan_duplicates()
    s = plan["summary"]
    print(f"   检查相簿: {s['checked_albums']} | 有重复的相簿: {s['albums_with_dups']} | 待删照片: {s['total_delete']}")
    for a in plan["albums"][:20]:
        print(f"   📁 {a['album']}: {len(a['delete'])} 张重复")
    if s["albums_with_dups"] > 20:
        print(f"   … 共 {s['albums_with_dups']} 个相簿")
    PLAN_FILE.write_text(json.dumps(plan, ensure_ascii=False, indent=1))
    print(f"\n✅ 清单已保存: {PLAN_FILE}")
    print("   人工确认后执行: python3 dedupe_photos.py --execute")


if __name__ == "__main__":
    main()
