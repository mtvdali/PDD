#!/usr/bin/env python3
"""
提取 Yupoo 相册并生成 Swift 代码 - v2
使用 BeautifulSoup 解析 HTML
"""

import json
import re
import requests
from urllib.parse import urljoin, urlparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from bs4 import BeautifulSoup

HEADERS = {
    'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
}

def get_base_url(url):
    parsed = urlparse(url)
    return f"{parsed.scheme}://{parsed.netloc}"

def extract_albums(html, base_url):
    """从 HTML 中提取相册"""
    albums = []
    soup = BeautifulSoup(html, 'html.parser')
    
    # 查找所有链接
    for link in soup.find_all('a', href=True):
        href = link.get('href', '')
        text = link.get_text(strip=True)
        
        # 只匹配相册链接
        if '/albums/' in href and text and len(text) > 1 and len(text) < 100:
            full_url = urljoin(base_url, href)
            # 清理 URL
            full_url = re.sub(r'\?.*$', '', full_url)
            albums.append({'name': text, 'url': full_url})
    
    return albums

def fetch_site(url):
    """获取单个站点的相册"""
    try:
        base = get_base_url(url)
        paths = ['/albums?tab=gallery', '/albums', '/categories', '']
        all_albums = []
        
        for path in paths:
            try:
                full = base + path if path else url
                r = requests.get(full, headers=HEADERS, timeout=15)
                if r.status_code == 200:
                    albums = extract_albums(r.text, base)
                    all_albums.extend(albums)
                    if len(albums) > 10:
                        break  # 找到足够多的相册就停止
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
    with open('/Users/ootd/image_app/_batch10_clean.txt', 'r') as f:
        urls = [l.strip() for l in f if l.strip().startswith('http')]
    
    print(f"URLs: {len(urls)}")
    
    all_albums = []
    done = 0
    
    with ThreadPoolExecutor(max_workers=8) as ex:
        futures = {ex.submit(fetch_site, u): u for u in urls}
        for f in as_completed(futures):
            url, albums = f.result()
            all_albums.extend(albums)
            done += 1
            if done % 50 == 0:
                print(f"  {done}/{len(urls)} done, albums: {len(all_albums)}")
    
    # 全局去重
    seen = set()
    unique = []
    for a in all_albums:
        if a['url'] not in seen:
            seen.add(a['url'])
            unique.append(a)
    
    print(f"\nTotal unique albums: {len(unique)}")
    
    # 生成 Swift
    lines = ['let yupooAlbums: [AlbumSource] = [']
    for a in unique[:8000]:
        name = a['name'].replace('"', '\\"').replace('\n', ' ')
        lines.append(f'    AlbumSource(name: "{name}", url: "{a["url"]}"),')
    lines.append(']')
    
    swift = '\n'.join(lines)
    
    with open('/Users/ootd/image_app/mac_new/Sources/NewMacImageSearchApp/AlbumsList.swift', 'w') as f:
        f.write('import Foundation\n\nstruct AlbumSource: Identifiable, Codable {\n')
        f.write('    let id = UUID()\n    let name: String\n    let url: String\n}\n\n')
        f.write(swift + '\n')
    
    print(f"Saved: {len(unique)} albums -> AlbumsList.swift")

if __name__ == '__main__':
    main()
