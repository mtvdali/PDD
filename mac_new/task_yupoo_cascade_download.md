# Yupoo 批量下载集成 — 2026-06-27

## 目标
为 ImageSearchMac 添加一键下载 Yupoo 分类页所有子相册（139个）的功能。

## 技术方案
**纯 Python 脚本 + Swift Process 调用**，无需内置浏览器。

### 1. yupoo_cascade_download.py（新建）
路径：`~/image_app/mac_new/yupoo_cascade_download.py`
- 访问 `https://{user}.x.yupoo.com/categories?page=N`
- 从 HTML 解析子相册链接（正则：`class="album__main" title="相册名" href="/albums/数字"`）
- 从相册页提取图片 URL（优先从 `window.__INITIAL_STATE__` JSON，备选 HTML img）
- 并发下载（ThreadPoolExecutor，默认 8 并发）
- 自动过滤 < 30KB 系统占位图
- 支持翻页（`--pages 2` 覆盖全部 139 个子相册）
- 尺寸转换：URL 中的 `/large.` → `/small.`（thumb）或 `/medium.`（medium）

**关键发现**：
- Yupoo categories 页 HTML 中子相册链接格式：`/albums/176825843?uid=1&isSubCate=false&referrercate=`
- 相册名在 `<a title="...">` 属性中
- 图片在 `window.__INITIAL_STATE__` JSON 中，或 `data-src` 属性
- 不需要 Playwright，直接 requests + HTML 解析即可

### 2. AppCore.swift 修改
- `runYupooDownload()` 函数：用 Process 调用 python3 执行脚本
- `AlbumSourcesView` 新增状态：`isDownloading`, `downloadLog`, `showDownloadSheet`
- 新增"下载全部"按钮（`.buttonStyle(.borderedProminent)`，带 `arrow.down.circle` 图标）
- 新增 `DownloadAllSheet` 设置面板：用户名、页数、尺寸选择
- Python 路径：`/Users/ootd/Library/Application Support/QClaw/python/bin/python3.11`

### 3. Package.swift
- 资源声明：`Resources/yupoo_cascade_download.py`（`.copy()`）

## 构建结果
- Debug & Release 构建成功（无 error）
- 可执行文件：`~/image_app/mac_new/dist/NewMacImageSearchApp`
- 依赖：纯 requests（pip3 install requests），无 Playwright

## 验证结果
```
📂 [1] 解析分类页 → ✅ 找到 120 个子相册
📂 [2] 解析分类页 → ✅ 找到 19 个子相册
✅ 共 139 个子相册，开始下载...
```
- 过滤系统图生效（每相册找到 5 张，只下载 2 张，3 张 < 30KB 被过滤）

## 使用方式
1. 打开应用 → 相册源标签页
2. 点击「下载全部」按钮
3. 设置用户名、页数（默认 2）、图片尺寸（默认 thumb）
4. 确认开始下载

## 未解决问题
- 需要 Python 依赖 requests（已安装）
- Python 路径硬编码，需考虑通用化
