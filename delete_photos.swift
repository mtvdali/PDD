#!/usr/bin/env swift
// delete_photos.swift — 按 .dedupe_plan.json 用 PhotoKit 删除重复照片（进"最近删除"）
// 用法: delete_photos <plan.json>
// 说明: JXA 和 PyObjC 对 Photos 框架的桥接均残缺（PHAsset 类方法不可访问），
//       故用 Swift 直接调 PhotoKit。批量一次删除会报 PHPhotosError 3072，
//       因此分批（每批 50 张）删除，批次失败则逐张重试并记录失败 uuid。
import Foundation
import Photos

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write("用法: delete_photos <plan.json>\n".data(using: .utf8)!)
    exit(2)
}
let planPath = CommandLine.arguments[1]

// 1. 读清单
guard let data = FileManager.default.contents(atPath: planPath),
      let plan = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let albums = plan["albums"] as? [[String: Any]] else {
    FileHandle.standardError.write("❌ 无法解析清单: \(planPath)\n".data(using: .utf8)!)
    exit(2)
}
var ids: [String] = []
for album in albums {
    if let del = album["delete"] as? [[String: Any]] {
        for d in del {
            if let uuid = d["uuid"] as? String { ids.append(uuid) }
        }
    }
}
print("📋 待删除 \(ids.count) 张重复照片（\(albums.count) 个相簿）")
if ids.isEmpty { print("清单为空，无需删除"); exit(0) }

// 2. 照片库授权（已授权则跳过；首次会弹窗）
if PHPhotoLibrary.authorizationStatus() == .notDetermined {
    PHPhotoLibrary.requestAuthorization { _ in }
}
guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
    FileHandle.standardError.write("❌ 照片权限未授权（readWrite），请到 系统设置→隐私与安全性→照片 授权后重试\n".data(using: .utf8)!)
    exit(3)
}

// 3. 按 localIdentifier 取 assets
let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
var assets: [PHAsset] = []
for i in 0..<result.count { assets.append(result.object(at: i)) }
print("🔍 找到 \(assets.count) 个 asset")

// 4. 分批删除；批次失败则逐张重试
let BATCH = 50
var deleted = 0
var failedIDs: [String] = []

func runChange(_ change: @escaping () -> Void, id: String) -> Bool {
    var done = false
    var ok = false
    PHPhotoLibrary.shared().performChanges(change) { success, _ in
        ok = success
        done = true
    }
    while !done {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
    }
    return ok
}

for start in stride(from: 0, to: assets.count, by: BATCH) {
    let end = min(start + BATCH, assets.count)
    let batch = Array(assets[start..<end])
    let batchIDs = ids[start..<end].map { $0 }
    if runChange({ PHAssetChangeRequest.deleteAssets(batch as NSArray) }, id: "batch \(start)") {
        deleted += batch.count
        print("   ✅ 批次 \(start+1)-\(end): 删除 \(batch.count) 张")
    } else {
        print("   ⚠️ 批次 \(start+1)-\(end) 失败（\(batch.count) 张），逐张重试…")
        for (i, asset) in batch.enumerated() {
            let single = [asset]
            if runChange({ PHAssetChangeRequest.deleteAssets(single as NSArray) }, id: batchIDs[i]) {
                deleted += 1
            } else {
                failedIDs.append(batchIDs[i])
            }
        }
    }
}

// 5. 汇总
if failedIDs.isEmpty {
    print("✅ 全部完成：已删除 \(deleted) 张重复照片（进入最近删除，30 天内可恢复）")
    exit(0)
} else {
    let failPath = (planPath as NSString).deletingLastPathComponent + "/.dedupe_failed.json"
    try? (failedIDs as NSArray).write(toFile: failPath, atomically: true)
    FileHandle.standardError.write("⚠️ 完成：成功 \(deleted) 张，失败 \(failedIDs.count) 张（清单: \(failPath)）\n".data(using: .utf8)!)
    exit(1)
}
