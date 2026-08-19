#!/usr/bin/env python3
"""
简化版：提取相册并直接生成 Swift 数组代码
"""

import json
import re
import requests
from urllib.parse import urljoin, urlparse
from concurrent.futures import ThreadPoolExecutor, as_completed

HEADERS = {
    'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
}

def get_base_url(url):
    parsed = urlparse(url)
    return f"{parsed.scheme}://{parsed.netloc}"

def extract_albums_from_html(html, base_url):
    """从 HTML 中提取相册链接 - 使用正则更轻量"""
    albums = []
    # 查找所有相册链接和标题
    # 模式1: <a href="/albums/123456" ...>标题</a>
    pattern1 = r'<a[^>]*href="(/albums/\d+)"[^>]*>\s*<[^>]*>\s*([^<]+)</'
    for match in re.finditer(pattern1, html):
        href = match.group(1)
        title = match.group(2).strip()
        if title and len(title) > 1:
            albums.append({
                'name': title,
                'url': base_url + href
            })
    
    # 模式2: 从相册列表页提取
    pattern2 = r'<a[^>]*href="(/photos/[^/]+/albums)"[^>]*>([^<]+)</a>'
    for match in re.finditer(pattern2, html):
        href = match.group(1)
        title = match.group(2).strip()
        if title and len(title) > 1:
            albums.append({
                'name': title,
                'url': base_url + href
            })
    
    return albums

def fetch_site_albums(url):
    """获取单个站点的所有相册"""
    try:
        base_url = get_base_url(url)
        
        # 尝试多个路径
        paths = ['/categories', '/albums', '/albums?tab=gallery', '']
        all_albums = []
        
        for path in paths:
            try:
                full_url = base_url + path if path else url
                resp = requests.get(full_url, headers=HEADERS, timeout=10)
                if resp.status_code == 200:
                    albums = extract_albums_from_html(resp.text, base_url)
                    all_albums.extend(albums)
            except:
                continue
        
        # 去重
        seen = set()
        unique = []
        for a in all_albums:
            if a['url'] not in seen:
                seen.add(a['url'])
                unique.append(a)
        
        return url, unique
        
    except Exception as e:
        return url, []

def main():
    # 读取网址列表
    with open('/Users/ootd/image_app/_batch10_clean.txt', 'r', encoding='utf-8') as f:
        urls = [line.strip() for line in f if line.strip() and line.strip().startswith('http')]
    
    print(f"Total URLs: {len(urls)}")
    
    # 并发处理 - 限制10个并发避免被封
    all_albums = []
    completed = 0
    
    with ThreadPoolExecutor(max_workers=5) as executor:
        futures = {executor.submit(fetch_site_albums, url): url for url in urls}
        for future in as_completed(futures):
            url, albums = future.result()
            all_albums.extend(albums)
            completed += 1
            if completed % 50 == 0:
                print(f"Progress: {completed}/{len(urls)}, albums so far: {len(all_albums)}")
    
    # 全局去重
    seen = set()
    unique_albums = []
    for a in all_albums:
        if a['url'] not in seen:
            seen.add(a['url'])
            unique_albums.append(a)
    
    print(f"\nTotal unique albums: {len(unique_albums)}")
    
    # 生成 Swift 代码
    swift_lines = ['let yupooAlbums: [AlbumSource] = [']
    for album in unique_albums[:5000]:  # 限制最多5000个
        name = album['name'].replace('"', '\\"').replace('\n', ' ')
        url = album['url']
        swift_lines.append(f'    AlbumSource(name: "{name}", url: "{url}"),')
    swift_lines.append(']')
    
    swift_code = '\n'.join(swift_lines)
    
    # 保存 Swift 文件
    with open('/Users/ootd/image_app/mac_new/Sources/NewMacImageSearchApp/AlbumsList.swift', 'w', encoding='utf-8') as f:
        f.write('''import Foundation

struct AlbumSource: Identifiable, Codable {
    let id = UUID()
    let name: String
    let url: String
}

// 自动生成的相册源列表
''')
        f.write(swift_code)
        f.write('\n')
    
    print(f"Saved to AlbumsList.swift ({len(unique_albums)} albums)")

if __name__ == '__main__':
    main()
