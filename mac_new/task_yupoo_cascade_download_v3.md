# Yupoo 批量下载 v3.0 — 2026-06-27

## 目标
1. 从 `https://donlishishang.x.yupoo.com/categories` 下载所有图片，不重复、不遗漏
2. 将相册源更新为实际的 139 个专辑 URL

## 技术方案

### 下载脚本：yupoo_cascade_download.py v3.0
- **Playwright** 渲染 JS 页面（滚动加载全部图片，不遗漏）
- **Manifest 防重**：每个相册一个 JSON，记录已下载 URL，二次运行跳过
- **并发下载**：ThreadPoolExecutor 默认 8 并发
- **系统图过滤**：< 25KB 自动跳过
- **稳定检测**：滚动 3 次数量不变则停止，最多 10 次
- **可中断续传**：manifest 持久化，关闭后再次运行自动跳过已下载

### 关键参数
| 参数 | 说明 |
|---|---|
| `--user donlishishang` | Yupoo 用户名 |
| `--pages 2` | 分类页（覆盖全部 139 专辑） |
| `--size thumb` | 尺寸（small.jpg 省空间） |
| `--albums-only` | 只解析列表，不下载 |
| `--album "关键词"` | 只下载指定相册（模糊匹配） |

### 验证结果
```
Playwright 渲染 ✅
  绿破洞 36-45 → 3 张（专辑实际只有3张）
  凯蒂猫 36-44 → 19 张（滚动加载全部）
  总专辑数: 139 个 ✅
```

### 相册源更新：AlbumsList.swift
- 原有 385 个用户级地址 → 替换为 139 个实际专辑 URL
- 格式：`("专辑名", "https://.../albums/数字?uid=1&isSubCate=false&referrercate=")`

## 文件变更
| 文件 | 变更 |
|---|---|
| `Resources/yupoo_cascade_download.py` | 重写 v3.0（Playwright + manifest） |
| `Sources/.../AlbumsList.swift` | 替换为 139 个实际专辑 URL |
| `Package.swift` | 添加脚本资源 |

## 构建
- Release 构建成功，无 error
- 输出：`~/image_app/mac_new/dist/NewMacImageSearchApp`（1.9MB）
