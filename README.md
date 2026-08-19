# PDD — image_app 全套代码

Yupoo 图片下载/同步/索引工具集 + macOS 图片索引应用（NewMacImageSearchApp「图片索引」）。

## 目录结构

```
├── mac_new/                 # macOS 应用（SwiftUI + SQLite + Vision）
│   ├── Package.swift        # SPM 工程
│   ├── Sources/             # 应用源码（AppCore.swift 主逻辑）
│   ├── dist/                # 打包产物 NewMacImageSearchApp.app（ad-hoc 签名，可直接运行）
│   └── *.py                 # 下载/同步/导入辅助脚本
├── ootd.py                  # yupoo 图片下载 CLI
├── yupoo_photos_sync.py     # Yupoo → Photos 同步守护
├── batch_fill_download.py   # 多账号批量补下载（--workers 并发）
├── import_to_photos.py      # 导入系统照片库
├── dedupe_photos.py         # 重复照片检测/清理
├── delete_photos.swift      # 照片删除工具源码
└── *.json / *.txt           # 相册 URL / 配置数据
```

## 快速开始（macOS 应用）

```bash
cd mac_new
swift build -c release          # 构建
bash ../_package_app.sh         # 打包 .app（ad-hoc 签名）
open dist/NewMacImageSearchApp.app
```

应用功能：本地图片索引（339k+ 张）、以图搜图（Vision 特征向量）、文字搜索、重复检测、EXIF/AI 描述、缩略图硬件加速加载（ImageIO 降采样）。

## 图片同步

```bash
# Yupoo → Photos 同步守护（60s 轮询，单进程）
python3 yupoo_photos_sync.py --daemon

# 批量补下载（用户列表默认 /tmp/final_users.json）
python3 batch_fill_download.py --users u1,u2 --workers 8
```

## 硬件加速说明

图片加载管线参考 macOS ImageIO/Photos 原理：
- ImageIO `CGImageSourceCreateThumbnailAtIndex` 解码时直接降采样（硬件解码器）
- 放大镜/详情页/查询图均不产生全尺寸位图
- 缩略图内存缓存带 countLimit/totalCostLimit 上限

## 数据说明

- 同步状态（`.photos_sync_state.json`）与日志不入库，运行后自动生成
- 相册 URL 数据（`.album_urls.json`、`yupoo_albums.json`）为公开的 yupoo 店铺相册链接
