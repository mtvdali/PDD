#!/usr/bin/env python3
"""
Yupoo 相册批量下载脚本 v2.0 (同步版本)
2026-06-27

功能：
- 从 _batch10_clean.txt 读取相册首页列表
- 遍历每个相册，提取所有子相册链接
- 进入每个子相册，下载所有图片（使用缩略图避免磁盘爆炸）
- 支持断点续传（跳过已存在的文件）

使用：
  python3 yupoo_batch_download.py [--limit N] [--start N] [--size thumb|medium|large]
  
参数：
  --limit N    限制下载前 N 个相册（用于测试）
  --start N    从第 N 个相册开始（用于断点续传）
  --size S     图片尺寸: thumb(~100KB) | medium(~500KB) | large(~3MB)

依赖：
  pip3 install playwright requests
  playwright install chromium
"""

import os
import re
import sys
import time
import json
from pathlib import Path
from urllib.parse import urlparse
import argparse
from datetime import datetime

try:
    from playwright.sync_api import sync_playwright
    import urllib.request
    import urllib.error
except ImportError as e:
    print(f"❌ 缺少依赖: {e}")
    print("请运行: pip3 install playwright && playwright install chromium")
    sys.exit(1)

# ==================== 配置 ====================

BASE_DIR = Path.home() / "Pictures" / "Yupoo"
BATCH_FILE = Path(__file__).parent / "_batch10_clean.txt"

# 超时配置
PAGE_TIMEOUT = 30000  # 页面加载超时 (ms)
DOWNLOAD_TIMEOUT = 30  # 单张图片下载超时 (s)

# 重试
MAX_RETRIES = 3

# ==================== 工具函数 ====================

def sanitize_name(name: str, max_length: int = 200) -> str:
    """清理文件夹名（移除非法字符并截断）"""
    # 移除 Windows/macOS 不允许的字符
    name = re.sub(r'[<>:"/\\|?*\0]', '', name)
    # 移除多余空白
    name = ' '.join(name.split())
    # 截断
    if len(name) > max_length:
        name = name[:max_length]
    return name.strip('. ') or f"album_{datetime.now().strftime('%H%M%S')}"


def extract_subalbums(page, album_url: str) -> list[dict]:
    """
    提取相册首页的所有子相册链接
    返回: [{"name": str, "url": str}, ...]
    """
    print(f"  📂 提取子相册: {album_url}")
    
    try:
        page.goto(album_url, timeout=PAGE_TIMEOUT, wait_until="networkidle")
        page.wait_for_timeout(2000)
        
        # 提取子相册链接
        subalbums = page.evaluate("""() => {
            const results = [];
            
            // 方式1: categories 页面
            document.querySelectorAll('a[href*="/categories/"]').forEach(a => {
                const href = a.href;
                const name = a.textContent.trim() || a.querySelector('img')?.alt || '';
                if (href && href.includes('yupoo.com')) {
                    results.push({ name: name || href.split('/').pop(), url: href });
                }
            });
            
            // 方式2: albums 页面
            document.querySelectorAll('a[href*="/albums/"]').forEach(a => {
                const href = a.href;
                const name = a.textContent.trim() || a.getAttribute('title') || '';
                if (href && href.includes('yupoo.com')) {
                    results.push({ name: name || href.split('/').pop(), url: href });
                }
            });
            
            // 方式3: 普通相册区块
            document.querySelectorAll('.album-item a, .sub-album a, [class*="album"] a').forEach(a => {
                const href = a.href;
                if (href && href.includes('yupoo.com') && !href.includes('large.')) {
                    const name = a.textContent.trim() || 
                                 a.querySelector('img')?.alt || 
                                 a.getAttribute('title') || '';
                    results.push({ name: name || 'sub_' + results.length, url: href });
                }
            });
            
            // 去重
            const seen = new Set();
            return results.filter(item => {
                if (seen.has(item.url)) return false;
                seen.add(item.url);
                return true;
            });
        }""")
        
        if subalbums:
            print(f"    ✅ 找到 {len(subalbums)} 个子相册")
        else:
            print(f"    ⚠️ 未找到子相册（当作单页相册处理）")
            name = urlparse(album_url).netloc.split('.')[0] or "main"
            subalbums = [{"name": name, "url": album_url}]
        
        return subalbums
        
    except Exception as e:
        print(f"    ❌ 提取失败: {e}")
        return []


def extract_images(page, subalbum_url: str) -> list[str]:
    """
    提取子相册的所有图片链接
    """
    print(f"    🖼️  提取图片: {subalbum_url}")
    
    try:
        page.goto(subalbum_url, timeout=PAGE_TIMEOUT, wait_until="networkidle")
        page.wait_for_timeout(3000)
        
        # 滚动加载所有图片
        for _ in range(5):
            page.evaluate("window.scrollTo(0, document.body.scrollHeight)")
            page.wait_for_timeout(500)
        
        # 提取图片 URL
        images = page.evaluate("""() => {
            const imgs = [];
            
            document.querySelectorAll('img').forEach(img => {
                let src = img.src || img.dataset.src || '';
                if (src && (src.includes('x.yupoo.com') || src.includes('yupoo.com'))) {
                    if (src.includes('/large.') || src.includes('/medium.') || src.includes('/thumb.')) {
                        imgs.push(src);
                    }
                }
            });
            
            // 也检查背景图
            document.querySelectorAll('[style*="background"]').forEach(el => {
                const match = el.style.backgroundImage.match(/url\\(['"]?(.+?)['"]?\\)/);
                if (match && match[1].includes('yupoo.com')) {
                    imgs.push(match[1]);
                }
            });
            
            return [...new Set(imgs)];
        }""")
        
        print(f"      ✅ 找到 {len(images)} 张图片")
        return images
        
    except Exception as e:
        print(f"      ❌ 提取失败: {e}")
        return []


def download_image(url: str, dest: Path, size: str = "thumb") -> bool:
    """
    下载单张图片
    """
    # 转换尺寸
    if size == "thumb":
        download_url = re.sub(r'/large\.', '/thumb.', url)
        download_url = re.sub(r'/medium\.', '/thumb.', download_url)
    elif size == "medium":
        download_url = re.sub(r'/large\.', '/medium.', url)
        download_url = re.sub(r'/thumb\.', '/medium.', download_url)
    else:  # large
        download_url = re.sub(r'/thumb\.', '/large.', url)
        download_url = re.sub(r'/medium\.', '/large.', download_url)
    
    # 跳过已存在文件（> 5KB）
    if dest.exists() and dest.stat().st_size > 5120:
        return True
    
    # 下载
    for attempt in range(MAX_RETRIES):
        try:
            req = urllib.request.Request(
                download_url,
                headers={
                    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36",
                    "Referer": "https://x.yupoo.com/"
                }
            )
            with urllib.request.urlopen(req, timeout=DOWNLOAD_TIMEOUT) as resp:
                if resp.status == 200:
                    dest.write_bytes(resp.read())
                    return True
                else:
                    print(f"        ⚠️ HTTP {resp.status}")
        except Exception as e:
            if attempt < MAX_RETRIES - 1:
                time.sleep(1)
            else:
                print(f"        ❌ 下载失败: {e}")
    
    return False


def download_subalbum(page, subalbum: dict, album_name: str, size: str) -> int:
    """
    下载单个子相册的所有图片
    返回: 成功下载的图片数
    """
    subalbum_name = sanitize_name(subalbum["name"])
    subalbum_url = subalbum["url"]
    
    # 创建目录
    dest_dir = BASE_DIR / album_name / subalbum_name
    dest_dir.mkdir(parents=True, exist_ok=True)
    
    # 提取图片链接
    images = extract_images(page, subalbum_url)
    
    if not images:
        return 0
    
    # 下载图片
    success = 0
    for idx, img_url in enumerate(images):
        dest = dest_dir / f"{idx:04d}.jpg"
        if download_image(img_url, dest, size):
            success += 1
        
        # 进度
        if (idx + 1) % 10 == 0:
            print(f"      进度: {idx+1}/{len(images)}")
    
    print(f"    📥 下载完成: {success}/{len(images)} 张 → {dest_dir}")
    return success


def process_album(page, album_url: str, album_idx: int, total: int, size: str) -> int:
    """
    处理单个相册（提取子相册 + 下载所有图片）
    返回: 成功下载的图片总数
    """
    print(f"\n{'='*60}")
    print(f"[{album_idx}/{total}] 处理相册: {album_url}")
    print(f"{'='*60}")
    
    # 提取子相册
    subalbums = extract_subalbums(page, album_url)
    
    if not subalbums:
        print(f"  ❌ 未找到任何子相册，跳过")
        return 0
    
    # 相册名
    album_name = urlparse(album_url).netloc.split('.')[0]
    if not album_name or album_name == 'x':
        album_name = f"album_{album_idx}"
    album_name = sanitize_name(album_name)
    
    # 下载每个子相册
    total_downloaded = 0
    for idx, subalbum in enumerate(subalbums, 1):
        print(f"  [{idx}/{len(subalbums)}] {subalbum['name'][:30]}")
        downloaded = download_subalbum(page, subalbum, album_name, size)
        total_downloaded += downloaded
    
    print(f"  ✅ 相册完成: 共下载 {total_downloaded} 张图片")
    return total_downloaded


def main():
    parser = argparse.ArgumentParser(description="Yupoo 相册批量下载")
    parser.add_argument("--limit", type=int, default=0, help="限制处理相册数（0=不限制）")
    parser.add_argument("--start", type=int, default=0, help="从第 N 个相册开始")
    parser.add_argument("--size", choices=["thumb", "medium", "large"], default="thumb",
                        help="图片尺寸（默认 thumb，避免磁盘爆炸）")
    args = parser.parse_args()
    
    # 读取相册列表
    if not BATCH_FILE.exists():
        print(f"❌ 找不到文件: {BATCH_FILE}")
        sys.exit(1)
    
    with open(BATCH_FILE) as f:
        albums = [line.strip() for line in f if line.strip() and not line.startswith('#')]
    
    print(f"📋 读取到 {len(albums)} 个相册地址")
    print(f"📁 下载目录: {BASE_DIR}")
    print(f"📐 图片尺寸: {args.size}")
    
    # 应用参数
    if args.start > 0:
        albums = albums[args.start:]
        print(f"   从第 {args.start+1} 个开始")
    if args.limit > 0:
        albums = albums[:args.limit]
        print(f"   限制处理前 {args.limit} 个")
    
    # 创建基础目录
    BASE_DIR.mkdir(parents=True, exist_ok=True)
    
    # 启动浏览器
    print(f"\n🚀 启动浏览器...", flush=True)
    start_time = datetime.now()
    total_images = 0
    
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        context = browser.new_context(
            user_agent="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"
        )
        page = context.new_page()
        
        # 处理每个相册
        for idx, album_url in enumerate(albums, 1):
            try:
                downloaded = process_album(page, album_url, idx, len(albums), args.size)
                total_images += downloaded
            except Exception as e:
                print(f"  ❌ 相册处理失败: {e}")
                continue
        
        browser.close()
    
    # 统计
    elapsed = datetime.now() - start_time
    print(f"\n{'='*60}")
    print(f"✅ 全部完成")
    print(f"   处理相册: {len(albums)} 个")
    print(f"   下载图片: {total_images} 张")
    print(f"   耗时: {elapsed}")
    print(f"{'='*60}")


if __name__ == "__main__":
    main()
