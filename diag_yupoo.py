#!/usr/bin/env python3
"""Yupoo 相册页懒加载诊断：查看滚动前后图片加载情况、滚动容器、加载机制"""
from playwright.sync_api import sync_playwright
import json

URL = "https://suteng888.x.yupoo.com/albums/250448537?uid=1&isSubCate=false&referrercate="

with sync_playwright() as p:
    b = p.chromium.launch(headless=True)
    page = b.new_page(viewport={"width": 1400, "height": 900})
    page.goto(URL, timeout=30000, wait_until="domcontentloaded")
    page.wait_for_timeout(3000)

    def snapshot(tag):
        info = page.evaluate("""() => {
            const imgs = [...document.querySelectorAll('img')];
            const yupoo = imgs.map(i => i.src || i.dataset.src || '')
                              .filter(s => s.includes('yupoo'));
            // 滚动容器候选
            const sc = [...document.querySelectorAll('*')]
                .filter(el => el.scrollHeight > el.clientHeight + 300)
                .map(el => ({tag: el.tagName, cls: String(el.className || '').slice(0, 80),
                             sh: el.scrollHeight, ch: el.clientHeight}));
            // 页面 JSON 里的图片
            const html = document.body.innerHTML;
            const m = html.match(/\\/\\/photo\\.yupoo\\.com\\/[^"|<>\\s]+/gi) || [];
            return {
                imgCount: imgs.length,
                yupooSrcs: yupoo,
                scrollers: sc.slice(0, 6),
                bodySH: document.body.scrollHeight,
                htmlPhoto: m.slice(0, 8),
                hasLoadMore: !!document.querySelector('[class*="load" i], [class*="more" i]'),
                loadMoreText: (() => {
                    const els = [...document.querySelectorAll('*')].filter(e => /加载|更多|load more/i.test(e.textContent || ''));
                    return els.slice(0, 3).map(e => (e.textContent || '').trim().slice(0, 40));
                })(),
            };
        }""")
        print(f"--- {tag} ---")
        print(json.dumps(info, ensure_ascii=False, indent=1)[:1500])
        print()

    snapshot("初始")

    # 滚动 5 次（模拟脚本逻辑：找容器滚动 + window 滚动）
    for i in range(5):
        page.evaluate("""() => {
            const sc = (() => {
                const all = document.querySelectorAll('*');
                let best = null;
                for (const el of all) {
                    if (el.scrollHeight > el.clientHeight + 300) {
                        if (!best || el.scrollHeight > best.scrollHeight) best = el;
                    }
                }
                return best || document.scrollingElement || document.documentElement;
            })();
            sc.scrollTop = sc.scrollHeight;
            const imgs = document.querySelectorAll('img');
            if (imgs.length) imgs[imgs.length - 1].scrollIntoView({block: 'end'});
            window.scrollTo(0, document.body.scrollHeight);
        }""")
        page.wait_for_timeout(1500)
        snapshot(f"滚动 {i + 1} 次后")

    b.close()
