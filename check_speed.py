#!/usr/bin/env python3
"""check_speed.py — 测守护导入速率（最后 N 个相册的时间戳间隔）

用法:
  python3 check_speed.py [N]     # N=取样相册数，默认 20
"""
import re, sys, json, statistics
from pathlib import Path

LOG = Path.home() / "image_app" / ".photos_sync.log"
STATE = Path.home() / "image_app" / ".photos_sync_state.json"
TOTAL = 48618  # 磁盘上有图相册总数（已实测）

def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 20
    rows = []
    for line in LOG.read_text().splitlines():
        m = re.match(r"^\[(\d{2}):(\d{2}):(\d{2})\] ✅ (.+?): (\d+) 张", line)
        if m and "后台启动" not in line and "同步守护" not in line:
            h, mi, s = int(m[1]), int(m[2]), int(m[3])
            rows.append((h * 3600 + mi * 60 + s, m.group(4), int(m.group(5))))
    # 只取当前守护的连续段：从最后往前，相邻间隔 > 600s 视为历史断层，截断
    rows = rows[-max(n * 2, 50):]
    cut = 0
    for i in range(len(rows) - 1, 0, -1):
        if rows[i][0] - rows[i - 1][0] > 600:
            cut = i
            break
    rows = rows[cut:]
    rows = rows[-n:]
    if len(rows) < 2:
        print(f"样本不足: {len(rows)} 条（守护可能刚启动或已停止）")
        return
    diffs = [b[0] - a[0] for a, b in zip(rows, rows[1:])]
    span = rows[-1][0] - rows[0][0]
    med = statistics.median(diffs)
    avg = sum(diffs) / len(diffs)
    rate = (len(rows) - 1) / span * 60  # 相册/分钟
    st = json.loads(STATE.read_text()) if STATE.exists() else {}
    tracked = len(st.get("albums", {}))
    remaining = max(0, TOTAL - tracked)
    hours = remaining / rate / 60 if rate > 0 else float("inf")
    print(f"样本: {len(rows)} 个相册 | 跨度: {span}s")
    print(f"间隔中位: {med:.0f}s/相册 | 平均: {avg:.0f}s/相册 | 速率: {rate:.2f} 相册/分钟")
    print(f"state 已跟踪: {tracked} | 估算剩余: {remaining} 相册 ≈ {hours:.1f} 小时 ≈ {hours/24:.1f} 天")

if __name__ == "__main__":
    main()
