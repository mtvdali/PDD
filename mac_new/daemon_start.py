#!/usr/bin/env python3
"""守护化启动 yupoo_batch_import.py，脱离调用方进程组/会话，防止被工具会话清理。"""
import os, sys, subprocess
from pathlib import Path

BASE = Path("/Users/ootd/image_app/mac_new")
LOG  = BASE / ".batch" / "batch.log"

def daemonize():
    # 第一层 fork：父进程退出，子进程成为孤儿
    if os.fork() > 0:
        os._exit(0)
    # 新会话（脱离控制终端和进程组）
    os.setsid()
    # 第二层 fork：确保不是会话组长，无法重新获得 TTY
    if os.fork() > 0:
        os._exit(0)

daemonize()

with open(LOG, "ab", 0) as f, open(os.devnull, "rb") as nul:
    subprocess.Popen(
        [sys.executable, str(BASE / "yupoo_batch_import.py"), "--no-playwright"],
        stdin=nul, stdout=f, stderr=f, close_fds=True,
        start_new_session=True,
    )

print(f"已守护化启动批处理，日志: {LOG}")
