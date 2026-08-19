#!/usr/bin/env python3
"""
批量提取多个 Yupoo 网站的分类相册
输入: _batch10_clean.txt (网址列表)
输出: all_albums.json (所有子相册聚合)
"""

import json
import re
import sys
import argparse
from pathlib import Path
from urllib.parse import urljoin, urlparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import requests
from bs4 import BeautifulSoup

# 请求配置
HEADERS = {
    'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
}

# 缓存文件
CACHE_FILE = '/Users/ootd/image_app/mac_new/all_albums_cache.json'

def load_cache():
    try:
        with open(CACHE_FILE, 'r', encoding='utf-8') as f:
            return json.load(f)
    except:
        return {}

def save_cache(cache):
    with open(CACHE_FILE, 'w', encoding='utf-8') as f:
        json.dump(cache, f, ensure_ascii=False, indent=2)

def get_base_url(url):
    """提取基础域名"""
    parsed = urlparse(url)
    return f"{parsed.scheme}://{parsed.netloc}"

def extract_albums_from_page(html, base_url):
    """从 HTML 中提取相册链接"""
    albums = []
    soup = BeautifulSoup(html, 'html.parser')
    
    # 查找所有相册链接
    # Yupoo 相册链接模式: /albums/xxxx 或 /photos/xxxx/albums
    for link in soup.find_all('a', href=True):
        href = link.get('href', '')
        title = link.get_text(strip=True)
        
        # 跳过非相册链接
        if not href or href.startswith('#') or href.startswith('javascript'):
            continue
            
        # 匹配相册链接模式
        if '/albums/' in href or ('/photos/' in href and '/albums' in href):
            full_url = urljoin(base_url, href)
            # 清理 URL，移除不必要的参数
            full_url = re.sub(r'\?.*$', '', full_url)  # 移除查询参数
            
            if title and len(title) > 1:
                albums.append({
                    'name': title,
                    'url': full_url
                })
    
    return albums

def fetch_category_page(url, cache):
    """获取分类页并提取相册"""
    if url in cache:
        print(f"[CACHE] {url}")
        return cache[url]
    
    try:
        base_url = get_base_url(url)
        
        # 尝试多个可能的分类页路径
        category_urls = [
            url,  # 原始 URL
            f"{base_url}/categories",  # 标准分类页
            f"{base_url}/categories/",  # 带斜杠
            f"{base_url}/albums",  # 相册列表
            f"{base_url}/albums?tab=gallery",  # 图库模式
        ]
        
        all_albums = []
        for cat_url in category_urls:
            try:
                resp = requests.get(cat_url, headers=HEADERS, timeout=15, allow_redirects=True)
                if resp.status_code == 200:
                    albums = extract_albums_from_page(resp.text, base_url)
                    if albums:
                        all_albums.extend(albums)
                        print(f"[OK] {cat_url} -> {len(albums)} albums")
            except Exception as e:
                continue
        
        # 去重
        seen = set()
        unique_albums = []
        for a in all_albums:
            if a['url'] not in seen:
                seen.add(a['url'])
                unique_albums.append(a)
        
        result = {
            'source_url': url,
            'base_url': base_url,
            'albums': unique_albums,
            'count': len(unique_albums)
        }
        
        cache[url] = result
        return result
        
    except Exception as e:
        print(f"[ERROR] {url}: {e}")
        return {
            'source_url': url,
            'base_url': get_base_url(url),
            'albums': [],
            'count': 0,
            'error': str(e)
        }

def main():
    parser = argparse.ArgumentParser(description="批量提取 Yupoo 网站分类相册")
    parser.add_argument("--input", "-i", default="/Users/ootd/image_app/_batch10_clean.txt",
                        help="输入网址列表文件")
    parser.add_argument("--output", "-o", default="/Users/ootd/image_app/mac_new/all_albums.json",
                        help="输出 JSON 文件")
    parser.add_argument("--workers", type=int, default=10, help="并发数 (默认 10)")
    parser.add_argument("--timeout", type=int, default=15, help="请求超时秒数 (默认 15)")
    parser.add_argument("--cache", default="/Users/ootd/image_app/mac_new/all_albums_cache.json",
                        help="缓存文件路径")
    args = parser.parse_args()

    global CACHE_FILE
    CACHE_FILE = args.cache

    # 读取网址列表
    input_path = args.input
    if not Path(input_path).exists():
        print(f"❌ 找不到文件: {input_path}"); sys.exit(1)
    with open(input_path, 'r', encoding='utf-8') as f:
        urls = [line.strip() for line in f if line.strip() and line.strip().startswith('http')]
    
    print(f"📋 Total URLs to process: {len(urls)}")
    print(f"📁 Output: {args.output}")
    print(f"🔧 Workers: {args.workers} | ⏱ Timeout: {args.timeout}s")
    
    # 加载缓存
    cache = load_cache()
    print(f"📌 Cached: {len(cache)} sites")
    
    # 并发处理
    results = []
    with ThreadPoolExecutor(max_workers=args.workers) as executor:
        futures = {executor.submit(fetch_category_page, url, cache): url for url in urls}
        for future in as_completed(futures):
            result = future.result()
            results.append(result)
            # 定期保存缓存
            if len(results) % 10 == 0:
                save_cache(cache)
                print(f"Progress: {len(results)}/{len(urls)}")
    
    # 最终保存
    save_cache(cache)
    
    # 汇总所有相册
    all_albums = []
    site_stats = []
    for r in results:
        site_stats.append({
            'source': r['source_url'],
            'base': r['base_url'],
            'count': r.get('count', 0)
        })
        all_albums.extend(r.get('albums', []))
    
    # 去重全局相册
    seen = set()
    unique_albums = []
    for a in all_albums:
        if a['url'] not in seen:
            seen.add(a['url'])
            unique_albums.append(a)
    
    # 保存结果
    output = {
        'total_sites': len(urls),
        'successful_sites': sum(1 for r in results if r.get('count', 0) > 0),
        'total_albums': len(unique_albums),
        'site_stats': site_stats,
        'albums': unique_albums
    }
    
    with open(args.output, 'w', encoding='utf-8') as f:
        json.dump(output, f, ensure_ascii=False, indent=2)
    
    print(f"\n{'='*50}")
    print(f"Total sites: {output['total_sites']}")
    print(f"Successful: {output['successful_sites']}")
    print(f"Total unique albums: {output['total_albums']}")
    print(f"Output: {args.output}")

if __name__ == '__main__':
    main()
