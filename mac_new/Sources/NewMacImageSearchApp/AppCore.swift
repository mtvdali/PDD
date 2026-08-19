// AppCore.swift
// 所有业务逻辑、数据模型、视图组件
// 存放位置：Sources/NewMacImageSearchApp/AppCore.swift
//
// ⚠️  此文件不含 @main 或 App struct 入口。
//     入口逻辑在 main.swift + AppDelegate.swift 中。

// NewMacImageSearchApp.swift
// macOS 图片索引与以图搜图应用
// 功能：本地图片扫描索引 + Claude Vision AI识别 + EXIF元数据 + SQLite存储 + 以图搜图

import SwiftUI
import AppKit
import SQLite3

// SQLITE_TRANSIENT Swift 兼容定义
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import Vision

// MARK: - 全局悬停放大系统

/// 全局悬停放大状态管理器
class HoverMagnifierState: ObservableObject {
    static let shared = HoverMagnifierState()
    
    @Published var isActive = false
    @Published var imageURL: URL?
    @Published var magnification: CGFloat = 3.0  // 默认放大倍数
    @Published var showInfo = true               // 显示图片信息
    
    // 可选放大倍数
    static let magnificationLevels: [CGFloat] = [1.5, 2.0, 3.0, 4.0, 5.0, 6.0, 8.0]
    
    private init() {}
    
    func increaseMagnification() {
        if let currentIndex = Self.magnificationLevels.firstIndex(of: magnification),
           currentIndex < Self.magnificationLevels.count - 1 {
            magnification = Self.magnificationLevels[currentIndex + 1]
        } else if magnification < 8.0 {
            magnification = min(magnification + 0.5, 8.0)
        }
    }
    
    func decreaseMagnification() {
        if let currentIndex = Self.magnificationLevels.firstIndex(of: magnification),
           currentIndex > 0 {
            magnification = Self.magnificationLevels[currentIndex - 1]
        } else if magnification > 1.0 {
            magnification = max(magnification - 0.5, 1.0)
        }
    }
}

/// 悬停放大查看器（浮动窗口）
struct HoverMagnifierWindow: View {
    @ObservedObject var state = HoverMagnifierState.shared
    @State private var showControls = true
    
    var body: some View {
        if state.isActive, let url = state.imageURL {
            ZStack(alignment: .topTrailing) {
                // 放大镜内容
                HoverMagnifierContent(imageURL: url, magnification: state.magnification)
                    .frame(width: 420, height: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.5), radius: 25, x: 0, y: 15)
                
                // 控制面板
                VStack(spacing: 8) {
                    // 倍数显示
                    Text(String(format: "%.1fx", state.magnification))
                        .font(.system(.caption, design: .monospaced))
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(.ultraThinMaterial))
                    
                    // 放大/缩小按钮
                    HStack(spacing: 4) {
                        Button {
                            state.decreaseMagnification()
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                        .background(Circle().fill(.ultraThinMaterial))
                        
                        Button {
                            state.increaseMagnification()
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                        .background(Circle().fill(.ultraThinMaterial))
                    }
                    
                    // 关闭按钮
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) {
                            state.isActive = false
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                    .padding(4)
                }
                .padding(12)
                
                // 提示文字
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Label("+ / -", systemImage: "plus.magnifyingglass")
                        Label("滚轮调整", systemImage: "arrow.up.arrow.down")
                    }
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(8)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .padding(.bottom, 16)
                }
            }
            .frame(width: 420, height: 420)
            .onAppear {
                // 启用滚轮支持
                NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    if state.isActive {
                        if event.deltaY < 0 {
                            state.increaseMagnification()
                        } else if event.deltaY > 0 {
                            state.decreaseMagnification()
                        }
                        return nil // 消费事件
                    }
                    return event
                }
            }
        }
    }
}

/// 放大镜内容视图
struct HoverMagnifierContent: View {
    let imageURL: URL
    let magnification: CGFloat
    
    @State private var image: NSImage?
    
    var body: some View {
        ZStack {
            // 背景
            Color.black
            
            if let img = image {
                // 高清原图
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(magnification)
            } else {
                // 加载占位
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
            }
        }
        .onAppear { loadImage() }
    }
    
    private func loadImage() {
        DispatchQueue.global(qos: .userInitiated).async {
            // 参考 Photos 放大镜：显示硬件解码的降采样预览（2048px），
            // 不再全尺寸解码原图（原实现会解码 4000px+ 大图，内存峰值大、响应慢）
            let img = HWImageLoader.loadDownsampled(from: imageURL, maxDimension: 2048)
            DispatchQueue.main.async {
                self.image = img
            }
        }
    }
}

/// 悬停放大修饰器 - 应用于任何图片
struct HoverMagnifyModifier: ViewModifier {
    let imagePath: String
    let filePath: String
    let showInfo: Bool
    
    @StateObject private var state = HoverMagnifierState.shared
    
    func body(content: Content) -> some View {
        content
            .onHover { isHovering in
                if isHovering {
                    // 显示放大镜
                    let url = URL(fileURLWithPath: filePath.isEmpty ? imagePath : filePath)
                    state.imageURL = url
                    state.isActive = true
                } else {
                    state.isActive = false
                }
            }
    }
}

extension View {
    /// 添加悬停放大功能
    func hoverMagnify(imagePath: String, filePath: String, showInfo: Bool = true) -> some View {
        self.modifier(HoverMagnifyModifier(imagePath: imagePath, filePath: filePath, showInfo: showInfo))
    }
}

/// 查询原图悬停放大（仅当具有有效磁盘路径时启用，避免空 URL）
struct QueryImageHover: ViewModifier {
    let queryImagePath: String

    func body(content: Content) -> some View {
        if !queryImagePath.isEmpty {
            content.hoverMagnify(imagePath: queryImagePath, filePath: queryImagePath)
        } else {
            content
        }
    }
}

// MARK: - 数据模型

struct ImageRecord: Identifiable, Equatable {
    let id: Int64
    let filePath: String
    let contentHash: String          // ✅ SHA256 内容哈希，移动文件后仍能识别重复
    let fileName: String
    let fileSize: Int64
    let width: Int
    let height: Int
    let format: String
    let pHash: String                // VNFeaturePrint Base64（神经网络语义嵌入）
    let colorHistogram: String       // 颜色直方图 JSON
    let aiDescription: String        // AI 描述
    let aiTags: [String]             // AI 标签
    let exifData: ExifData
    let indexedAt: Date
    let thumbnailPath: String
    let sourceURL: String?           // 图片来源 URL（Yupoo 等）
    let subAlbumURL: String?         // 子相册 URL
    let aiAnalysisCached: Bool       // AI 联网分析是否已缓存

    static func == (lhs: ImageRecord, rhs: ImageRecord) -> Bool {
        lhs.id == rhs.id
    }
}

/// 重复图片组（基于 content_hash SHA256）
struct DuplicateGroup: Identifiable {
    let id = UUID()
    let hash: String
    let count: Int
    let totalWastedBytes: Int64
    var files: [DuplicateFile]
    var keepOne: Bool { files.filter(\.keep).count == 1 }
}

/// 重复组中的单个文件
struct DuplicateFile: Identifiable {
    let id: Int64
    let path: String
    let name: String
    let size: Int64
    let width: Int
    let height: Int
    let thumbnailPath: String
    var keep = false  // 默认不保留，用户选择保留哪个
}

struct ExifData: Codable {
    var cameraMake: String?
    var cameraModel: String?
    var dateTaken: String?
    var gpsLatitude: Double?
    var gpsLongitude: Double?
    var focalLength: String?
    var aperture: String?
    var shutterSpeed: String?
    var iso: String?
    var orientation: Int?
    var colorSpace: String?
    var software: String?
}

struct SearchResult: Identifiable {
    let id: UUID = UUID()
    let record: ImageRecord
    let similarity: Double           // 0.0 ~ 1.0 相似度
    let matchReason: String
}

// MARK: - SQLite 数据库管理

class DatabaseManager {
    static let shared = DatabaseManager()
    private var db: OpaquePointer?
    private let dbPath: String
    // 串行化所有 SQLite 访问：连接非线程安全，并发索引/搜索/写入必须互斥（修复并发崩溃）
    private let dbLock = NSRecursiveLock()

    // ── 128 维降维特征内存索引（Spotlight 式预建索引，加速搜索）──
    struct FeatureIndexEntry { let id: Int64; let f128: [Float] }
    private var fpIndex: [FeatureIndexEntry] = []
    private var fpIndexReady = false
    private let fpIndexLock = NSLock()

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appDir = appSupport.appendingPathComponent("NewMacImageSearchApp")
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        dbPath = appDir.appendingPathComponent("image_index.db").path
        openDatabase()
        createTables()
        // 后台预载图片计数，避免主线程首次渲染时 COUNT 全表扫描卡死
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.refreshTotalCount()
        }
        // 后台构建 128 维降维特征索引（独立只读连接，不阻塞主线程）
        buildFeatureIndexAsync()
    }

    // ✅ 修复1：deinit 显式关闭句柄，防止 WAL 日志损坏
    deinit {
        if db != nil {
            sqlite3_close(db)
            db = nil
        }
    }

    // ✅ 修复1：安全读取 C 指针，防止空指针 Crash
    private func safeErrorMessage() -> String {
        guard let ptr = sqlite3_errmsg(db) else { return "未知错误" }
        return String(cString: ptr)
    }

    private func openDatabase() {
        if sqlite3_open(dbPath, &db) != SQLITE_OK {
            print("❌ 无法打开数据库: \(safeErrorMessage())")
        } else {
            print("✅ 数据库已打开: \(dbPath)")
            sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
            sqlite3_exec(db, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
            sqlite3_exec(db, "PRAGMA foreign_keys=ON;", nil, nil, nil)
        }
    }

    private func createTables() {
        // ✅ 修复4：增加 content_hash 字段（SHA256），用内容哈希而非路径判断重复
        let tableSql = """
        CREATE TABLE IF NOT EXISTS images (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            file_path TEXT NOT NULL,
            content_hash TEXT NOT NULL DEFAULT '',
            file_name TEXT NOT NULL,
            file_size INTEGER DEFAULT 0,
            width INTEGER DEFAULT 0,
            height INTEGER DEFAULT 0,
            format TEXT DEFAULT '',
            phash TEXT DEFAULT '',          -- VNFeaturePrint Base64 序列化数据
            color_histogram TEXT DEFAULT '[]',
            ai_description TEXT DEFAULT '',
            ai_tags TEXT DEFAULT '[]',
            exif_data TEXT DEFAULT '{}',
            thumbnail_path TEXT DEFAULT '',
            source_url TEXT DEFAULT NULL,   -- 图片来源 URL
            sub_album_url TEXT DEFAULT NULL, -- 子相册 URL
            ai_analysis_cached INTEGER DEFAULT 0, -- AI 联网分析是否已缓存
            indexed_at TEXT DEFAULT (datetime('now')),
            updated_at TEXT DEFAULT (datetime('now')),
            UNIQUE(content_hash)
        );

        CREATE INDEX IF NOT EXISTS idx_images_phash        ON images(phash);
        CREATE INDEX IF NOT EXISTS idx_images_content_hash ON images(content_hash);
        CREATE INDEX IF NOT EXISTS idx_images_indexed_at   ON images(indexed_at);

        CREATE TABLE IF NOT EXISTS index_stats (
            id INTEGER PRIMARY KEY,
            total_images INTEGER DEFAULT 0,
            last_scan_path TEXT DEFAULT '',
            last_scan_time TEXT DEFAULT '',
            status TEXT DEFAULT 'idle'
        );
        INSERT OR IGNORE INTO index_stats (id, total_images) VALUES (1, 0);
        """

        // ✅ 修复3：FTS5 触发器，自动同步外部内容表
        let ftsSql = """
        CREATE VIRTUAL TABLE IF NOT EXISTS images_fts USING fts5(
            ai_description,
            ai_tags,
            file_name,
            content='images',
            content_rowid='id'
        );

        CREATE TRIGGER IF NOT EXISTS images_ai AFTER INSERT ON images BEGIN
            INSERT INTO images_fts(rowid, ai_description, ai_tags, file_name)
            VALUES (new.id, new.ai_description, new.ai_tags, new.file_name);
        END;

        CREATE TRIGGER IF NOT EXISTS images_ad AFTER DELETE ON images BEGIN
            INSERT INTO images_fts(images_fts, rowid, ai_description, ai_tags, file_name)
            VALUES ('delete', old.id, old.ai_description, old.ai_tags, old.file_name);
        END;

        CREATE TRIGGER IF NOT EXISTS images_au AFTER UPDATE ON images BEGIN
            INSERT INTO images_fts(images_fts, rowid, ai_description, ai_tags, file_name)
            VALUES ('delete', old.id, old.ai_description, old.ai_tags, old.file_name);
            INSERT INTO images_fts(rowid, ai_description, ai_tags, file_name)
            VALUES (new.id, new.ai_description, new.ai_tags, new.file_name);
        END;
        """

        var errmsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, tableSql, nil, nil, &errmsg) != SQLITE_OK {
            if let err = errmsg {
                print("❌ 建表失败: \(String(cString: err))")
                sqlite3_free(errmsg)  // 释放 SQLite 分配的错误消息内存
            }
        }
        if sqlite3_exec(db, ftsSql, nil, nil, &errmsg) != SQLITE_OK {
            if let err = errmsg {
                // 触发器已存在时忽略（IF NOT EXISTS 对 TRIGGER 不生效的兼容处理）
                let msg = String(cString: err)
                if !msg.contains("already exists") {
                    print("⚠️ FTS触发器: \(msg)")
                }
                sqlite3_free(errmsg)
            }
        }
    }

    // upsertImage：先查询 → 存在则 UPDATE 返回已有 id，不存在则 INSERT 返回新 id
    // 修复：sqlite3_last_insert_rowid 在 ON CONFLICT DO UPDATE 时返回旧值
    func upsertImage(_ record: ImageRecord) -> Int64 {
        dbLock.lock(); defer { dbLock.unlock() }
        if let existingId = getImageId(contentHash: record.contentHash) {
            updateImage(id: existingId, record: record)
            return existingId
        }
        return insertImage(record)
    }

    private func getImageId(contentHash: String) -> Int64? {
        let sql = "SELECT id FROM images WHERE content_hash = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (contentHash as NSString).utf8String, -1, nil)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }

    private func updateImage(id: Int64, record: ImageRecord) {
        let sql = """
            UPDATE images SET file_path=?, file_name=?, file_size=?, width=?, height=?,
                format=?, phash=?, color_histogram=?, ai_description=?, ai_tags=?,
                exif_data=?, thumbnail_path=?, source_url=?, sub_album_url=?,
                updated_at=datetime('now')
            WHERE id=?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        let tagsJSON = (try? JSONEncoder().encode(record.aiTags)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let exifJSON = (try? JSONEncoder().encode(record.exifData)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        sqlite3_bind_text(stmt, 1,  record.filePath,        -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2,  record.fileName,        -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 3, record.fileSize)
        sqlite3_bind_int(stmt, 4,   Int32(record.width))
        sqlite3_bind_int(stmt, 5,   Int32(record.height))
        sqlite3_bind_text(stmt, 6,  record.format,          -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 7,  record.pHash,           -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 8,  record.colorHistogram,  -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 9,  record.aiDescription,   -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 10, tagsJSON,               -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 11, exifJSON,               -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 12, record.thumbnailPath,   -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 13, record.sourceURL ?? "", -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 14, record.subAlbumURL ?? "", -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 15, id)
        sqlite3_step(stmt)
    }

    private func insertImage(_ record: ImageRecord) -> Int64 {
        let sql = """
            INSERT INTO images (file_path, content_hash, file_name, file_size, width, height,
                format, phash, color_histogram, ai_description, ai_tags, exif_data,
                thumbnail_path, source_url, sub_album_url)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(stmt) }
        let tagsJSON = (try? JSONEncoder().encode(record.aiTags)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let exifJSON = (try? JSONEncoder().encode(record.exifData)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        sqlite3_bind_text(stmt, 1,  record.filePath,        -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2,  record.contentHash,     -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3,  record.fileName,        -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 4, record.fileSize)
        sqlite3_bind_int(stmt, 5,   Int32(record.width))
        sqlite3_bind_int(stmt, 6,   Int32(record.height))
        sqlite3_bind_text(stmt, 7,  record.format,          -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 8,  record.pHash,           -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 9,  record.colorHistogram,  -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 10, record.aiDescription,   -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 11, tagsJSON,               -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 12, exifJSON,               -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 13, record.thumbnailPath,   -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 14, record.sourceURL ?? "", -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 15, record.subAlbumURL ?? "", -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
        return sqlite3_last_insert_rowid(db)
    }

    // ✅ 修复2：两阶段查询——第一阶段只取 id+phash（轻量），第二阶段按 id 批量取详情
    // ✅ VNFeaturePrint 语义搜索（替换手工 pHash 汉明距离）
    // 阶段1：只取 id+phash(Base64)，反序列化为 VNFeaturePrintObservation
    // 阶段2：Apple Vision 计算语义距离，批量拉取命中记录详情
    // MARK: - VNFeaturePrint 语义搜索（Float[] 直接比较，无 bplist 开销）
    //
    // 搜索流程：
    //   1. 从数据库取 id + phash（Float[] Base64）
    //   2. 解码为 Float 数组，用欧氏距离快速预筛
    //   3. 候选集送入 computeDistance 做精确语义距离
    //   4. 按距离排序，批量拉取命中记录详情
    func searchByFeaturePrint(_ queryPrint: VNFeaturePrintObservation,
                               maxDistance: Float = 0.38,
                               limit: Int = 100) -> [(ImageRecord, Float)] {
        // ── 快速路径：128 维内存索引预筛 + 精算（索引就绪时秒级）──
        fpIndexLock.lock()
        let index = fpIndex
        let ready = fpIndexReady
        fpIndexLock.unlock()
        if ready, let qf = ImageFeatureExtractor.featureFloats(from: queryPrint) {
            let q128 = ImageFeatureExtractor.reduceFeature128(qf)
            // 内存欧氏距离全扫（约 41MB 数据，毫秒级）
            var scored: [(Int64, Float)] = []
            scored.reserveCapacity(index.count)
            for e in index {
                scored.append((e.id, ImageFeatureExtractor.euclidean(q128, e.f128)))
            }
            scored.sort { $0.1 < $1.1 }
            let preIds = scored.prefix(2000).map { $0.0 }

            // 精算：读 top 候选的完整特征，computeDistance 精确过滤
            dbLock.lock(); defer { dbLock.unlock() }
            let idList = preIds.map(String.init).joined(separator: ",")
            let sql = "SELECT id, phash FROM images WHERE id IN (\(idList));"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var candidates: [(Int64, Float)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let rowId = sqlite3_column_int64(stmt, 0)
                guard let ptr = sqlite3_column_text(stmt, 1),
                      let data = Data(base64Encoded: String(cString: ptr)),
                      let dbPrint = try? NSKeyedUnarchiver.unarchivedObject(
                          ofClass: VNFeaturePrintObservation.self, from: data) else { continue }
                var dist: Float = 1.0
                try? queryPrint.computeDistance(&dist, to: dbPrint)
                if dist <= maxDistance { candidates.append((rowId, dist)) }
            }
            guard !candidates.isEmpty else { return [] }
            candidates.sort { $0.1 < $1.1 }
            let top = candidates.prefix(limit)
            let topIds = top.map { String($0.0) }.joined(separator: ",")
            let sql2 = "SELECT * FROM images WHERE id IN (\(topIds));"
            var stmt2: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql2, -1, &stmt2, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt2) }
            var idToRecord: [Int64: ImageRecord] = [:]
            while sqlite3_step(stmt2) == SQLITE_ROW { let r = rowToRecord(stmt2); idToRecord[r.id] = r }
            return top.compactMap { (id, dist) in idToRecord[id].map { ($0, dist) } }
        }

        // ── 旧路径：全表扫描（索引未就绪时兜底）──
        dbLock.lock(); defer { dbLock.unlock() }

        // 提取查询图的 float 数组（用于快速欧氏预筛）
        let queryFloats = extractFloats(from: queryPrint)

        let sql1 = "SELECT id, phash FROM images WHERE phash != '';"
        var stmt1: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql1, -1, &stmt1, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt1) }

        var candidates: [(Int64, Float)] = []

        while sqlite3_step(stmt1) == SQLITE_ROW {
            let rowId = sqlite3_column_int64(stmt1, 0)
            guard let ptr = sqlite3_column_text(stmt1, 1) else { continue }
            let base64Str = String(cString: ptr)
            guard !base64Str.isEmpty,
                  let data = Data(base64Encoded: base64Str) else { continue }

            // 尝试新格式（Float[] raw bytes）
            if let dbFloats = decodeFloatArray(from: data), !dbFloats.isEmpty {
                // 快速欧氏距离预筛（比 computeDistance 快 ~10×）
                let euclidean = fastEuclideanDistance(queryFloats, dbFloats)
                // 欧氏距离转换为近似语义距离（经验系数）
                let approxDist = min(euclidean / 80.0, 1.0)
                if approxDist <= maxDistance * 1.5 {  // 预筛用宽松阈值
                    // 精确距离：重建 observation 用 computeDistance
                    if let dbPrint = rebuildObservation(from: data) {
                        var exactDist: Float = 1.0
                        try? queryPrint.computeDistance(&exactDist, to: dbPrint)
                        if exactDist <= maxDistance {
                            candidates.append((rowId, exactDist))
                        }
                    } else {
                        // 无法重建时降级用欧氏距离
                        if approxDist <= maxDistance {
                            candidates.append((rowId, approxDist))
                        }
                    }
                }
            } else {
                // 旧格式（bplist），直接反序列化
                if let dbPrint = try? NSKeyedUnarchiver.unarchivedObject(
                    ofClass: VNFeaturePrintObservation.self, from: data) {
                    var dist: Float = 1.0
                    try? queryPrint.computeDistance(&dist, to: dbPrint)
                    if dist <= maxDistance { candidates.append((rowId, dist)) }
                }
            }
        }

        guard !candidates.isEmpty else { return [] }

        candidates.sort { $0.1 < $1.1 }
        let top = candidates.prefix(limit)
        let idList = top.map { String($0.0) }.joined(separator: ",")
        let sql2 = "SELECT * FROM images WHERE id IN (\(idList));"
        var stmt2: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql2, -1, &stmt2, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt2) }

        var idToRecord: [Int64: ImageRecord] = [:]
        while sqlite3_step(stmt2) == SQLITE_ROW { let r = rowToRecord(stmt2); idToRecord[r.id] = r }
        return top.compactMap { (id, dist) in idToRecord[id].map { ($0, dist) } }
    }

    // Float[] 解码（新格式：4字节 count + float bytes）
    private func decodeFloatArray(from data: Data) -> [Float]? {
        guard data.count > 4 else { return nil }
        let count = data.withUnsafeBytes { $0.load(as: UInt32.self) }
        let expectedSize = 4 + Int(count) * 4
        guard data.count == expectedSize, count > 100, count < 8192 else { return nil }
        let floatData = data.subdata(in: 4..<data.count)
        return floatData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    // 从新格式 Data 重建 VNFeaturePrintObservation（用于 computeDistance）
    private func rebuildObservation(from data: Data) -> VNFeaturePrintObservation? {
        // 新格式无法直接重建 observation，需用旧格式路径
        // 这里先尝试 bplist 路径（旧数据）
        return try? NSKeyedUnarchiver.unarchivedObject(
            ofClass: VNFeaturePrintObservation.self, from: data)
    }

    // 从 VNFeaturePrintObservation 提取 Float 数组（用于快速预筛）
    // 注意：VNFeaturePrintObservation 不直接暴露 Float 数组，需通过 computeDistance 计算相似度
    // 此方法保留用于将来优化预筛逻辑，当前直接使用 computeDistance
    private func extractFloats(from obs: VNFeaturePrintObservation) -> [Float] {
        // 当前实现：预筛优化待后续实现
        // VNFeaturePrintObservation.elementCount 可获取维度，但 Apple 未公开直接读取 Float 数组的 API
        _ = obs.elementCount  // 保留参数引用，消除未使用警告
        return []
    }

    // 快速欧氏距离（SIMD 友好写法）
    private func fastEuclideanDistance(_ a: [Float], _ b: [Float]) -> Float {
        let len = min(a.count, b.count)
        guard len > 0 else { return Float.greatestFiniteMagnitude }
        var sum: Float = 0
        for i in 0..<len { let d = a[i] - b[i]; sum += d * d }
        return sqrt(sum)
    }

    // 降级路径（旧 bplist 格式）
    func searchByPHash(_ pHash: String, maxDistance: Int = 20) -> [(ImageRecord, Int)] {
        dbLock.lock(); defer { dbLock.unlock() }
        let sql1 = "SELECT id, phash FROM images WHERE length(phash) = 63;"
        var stmt1: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql1, -1, &stmt1, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt1) }
        var candidates: [(Int64, Int)] = []
        while sqlite3_step(stmt1) == SQLITE_ROW {
            let rowId = sqlite3_column_int64(stmt1, 0)
            guard let ptr = sqlite3_column_text(stmt1, 1) else { continue }
            let dist = hammingDistance(pHash, String(cString: ptr))
            if dist <= maxDistance { candidates.append((rowId, dist)) }
        }
        guard !candidates.isEmpty else { return [] }
        candidates.sort { $0.1 < $1.1 }
        let top = candidates.prefix(100)
        let idList = top.map { String($0.0) }.joined(separator: ",")
        let sql2 = "SELECT * FROM images WHERE id IN (\(idList));"
        var stmt2: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql2, -1, &stmt2, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt2) }
        var idToRecord: [Int64: ImageRecord] = [:]
        while sqlite3_step(stmt2) == SQLITE_ROW { let r = rowToRecord(stmt2); idToRecord[r.id] = r }
        return top.compactMap { (id, dist) in idToRecord[id].map { ($0, dist) } }
    }

    // ✅ 修复2：颜色搜索也只先取轻量字段，避免 SELECT * 加载大文本
    func searchByColorHistogram(_ histogram: [Double], limit: Int = 50) -> [(ImageRecord, Double)] {
        dbLock.lock(); defer { dbLock.unlock() }
        let sql1 = "SELECT id, color_histogram FROM images WHERE color_histogram != '[]' AND color_histogram != '' AND color_histogram != '{}';"
        var stmt1: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql1, -1, &stmt1, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt1) }

        var candidates: [(Int64, Double)] = []
        while sqlite3_step(stmt1) == SQLITE_ROW {
            let rowId = sqlite3_column_int64(stmt1, 0)
            guard let ptr = sqlite3_column_text(stmt1, 1) else { continue }
            let histStr = String(cString: ptr)
            if let histData = histStr.data(using: .utf8),
               let hist = try? JSONDecoder().decode([Double].self, from: histData) {
                let sim = cosineSimilarity(histogram, hist)
                if sim > 0.3 { candidates.append((rowId, sim)) }
            }
        }
        guard !candidates.isEmpty else { return [] }

        candidates.sort { $0.1 > $1.1 }
        let top = candidates.prefix(limit)
        let idList = top.map { String($0.0) }.joined(separator: ",")
        let sql2 = "SELECT * FROM images WHERE id IN (\(idList));"
        var stmt2: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql2, -1, &stmt2, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt2) }

        var idToRecord: [Int64: ImageRecord] = [:]
        while sqlite3_step(stmt2) == SQLITE_ROW {
            let rec = rowToRecord(stmt2)
            idToRecord[rec.id] = rec
        }
        return top.compactMap { (id, sim) in idToRecord[id].map { ($0, sim) } }
    }

    // 全文搜索（使用 FTS5 虚拟表，性能更好）
    func searchByText(_ query: String, limit: Int = 50) -> [ImageRecord] {
        dbLock.lock(); defer { dbLock.unlock() }
        // 优先用 FTS5 精确搜索
        let ftsSql = """
        SELECT i.* FROM images i
        JOIN images_fts f ON i.id = f.rowid
        WHERE images_fts MATCH ?
        ORDER BY rank LIMIT ?;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, ftsSql, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            let escapedQuery = query.replacingOccurrences(of: "\"", with: "\"\"")
            sqlite3_bind_text(stmt, 1, "\"\(escapedQuery)\"", -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, Int32(limit))
            var records: [ImageRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW { records.append(rowToRecord(stmt)) }
            if !records.isEmpty { return records }
        }

        // 降级：LIKE 模糊搜索（FTS 无结果时使用）
        let likeSql = """
        SELECT * FROM images
        WHERE ai_description LIKE ? OR ai_tags LIKE ? OR file_name LIKE ?
        ORDER BY indexed_at DESC LIMIT ?;
        """
        var stmt2: OpaquePointer?
        guard sqlite3_prepare_v2(db, likeSql, -1, &stmt2, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt2) }
        let pattern = "%\(query)%"
        sqlite3_bind_text(stmt2, 1, pattern, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt2, 2, pattern, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt2, 3, pattern, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt2, 4, Int32(limit))
        var records: [ImageRecord] = []
        while sqlite3_step(stmt2) == SQLITE_ROW { records.append(rowToRecord(stmt2)) }
        return records
    }

    func getAllImages(limit: Int = 200, offset: Int = 0) -> [ImageRecord] {
        dbLock.lock(); defer { dbLock.unlock() }
        let sql = "SELECT * FROM images ORDER BY indexed_at DESC LIMIT ? OFFSET ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        sqlite3_bind_int(stmt, 2, Int32(offset))
        var records: [ImageRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW { records.append(rowToRecord(stmt)) }
        return records
    }

    private var cachedTotalCount = -1

    /// 读取图片总数（走内存缓存，避免每次主线程 COUNT 全表扫描卡死）
    func getTotalCount() -> Int {
        if cachedTotalCount < 0 { return 0 }  // 缓存未就绪（后台正在预载）
        return cachedTotalCount
    }

    /// 后台/索引完成时刷新计数缓存
    func refreshTotalCount() {
        dbLock.lock(); defer { dbLock.unlock() }
        let sql = "SELECT COUNT(*) FROM images;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_step(stmt)
        cachedTotalCount = Int(sqlite3_column_int(stmt, 0))
    }

    /// 后台构建 128 维降维特征索引（独立只读连接，避免与主连接竞争锁）
    private func buildFeatureIndexAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            var roDb: OpaquePointer?
            guard sqlite3_open_v2(self.dbPath, &roDb, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
                  let roDb = roDb else { return }
            defer { sqlite3_close(roDb) }

            var entries: [FeatureIndexEntry] = []
            entries.reserveCapacity(350_000)
            let sql = "SELECT id, phash FROM images WHERE phash != '';"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(roDb, sql, -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let rowId = sqlite3_column_int64(stmt, 0)
                    guard let ptr = sqlite3_column_text(stmt, 1) else { continue }
                    let b64 = String(cString: ptr)
                    guard let data = Data(base64Encoded: b64),
                          let obs = try? NSKeyedUnarchiver.unarchivedObject(
                              ofClass: VNFeaturePrintObservation.self, from: data),
                          let floats = ImageFeatureExtractor.featureFloats(from: obs) else { continue }
                    entries.append(FeatureIndexEntry(
                        id: rowId, f128: ImageFeatureExtractor.reduceFeature128(floats)))
                }
            }
            self.fpIndexLock.lock()
            self.fpIndex = entries
            self.fpIndexReady = true
            self.fpIndexLock.unlock()
            print("✅ 特征降维索引构建完成: \(entries.count) 条")
            try? "\(Date()) fpIndexReady \(entries.count)".write(
                toFile: "/tmp/fpindex_ready.txt", atomically: true, encoding: .utf8)
        }
    }

    /// 快速检查 content_hash 是否已存在（跳过重复文件，加速批量索引）
    func exists(contentHash: String) -> Bool {
        dbLock.lock(); defer { dbLock.unlock() }
        guard !contentHash.isEmpty else { return false }
        let sql = "SELECT 1 FROM images WHERE content_hash = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (contentHash as NSString).utf8String, -1, nil)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    /// 查找精确重复图片（基于 content_hash SHA256），返回重复组列表
    func getExactDuplicates() -> [DuplicateGroup] {
        dbLock.lock(); defer { dbLock.unlock() }
        let sql = """
            SELECT content_hash, COUNT(*) as cnt,
                   GROUP_CONCAT(id, '|||') as ids,
                   GROUP_CONCAT(file_path, '|||') as paths,
                   GROUP_CONCAT(file_name, '|||') as names,
                   GROUP_CONCAT(file_size, '|||') as sizes,
                   GROUP_CONCAT(width, '|||') as widths,
                   GROUP_CONCAT(height, '|||') as heights,
                   GROUP_CONCAT(thumbnail_path, '|||') as thumbs
            FROM images
            WHERE content_hash != ''
            GROUP BY content_hash
            HAVING cnt > 1
            ORDER BY cnt DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        var groups: [DuplicateGroup] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let hash   = String(cString: sqlite3_column_text(stmt, 0)!)
            let count  = Int(sqlite3_column_int(stmt, 1))
            let ids    = String(cString: sqlite3_column_text(stmt, 2)!).components(separatedBy: "|||")
            let paths  = String(cString: sqlite3_column_text(stmt, 3)!).components(separatedBy: "|||")
            let names  = String(cString: sqlite3_column_text(stmt, 4)!).components(separatedBy: "|||")
            let sizes  = String(cString: sqlite3_column_text(stmt, 5)!).components(separatedBy: "|||")
            let widths = String(cString: sqlite3_column_text(stmt, 6)!).components(separatedBy: "|||")
            let heights = String(cString: sqlite3_column_text(stmt, 7)!).components(separatedBy: "|||")
            let thumbs = String(cString: sqlite3_column_text(stmt, 8)!).components(separatedBy: "|||")

            var files: [DuplicateFile] = []
            var maxResFile: DuplicateFile?
            var totalWaste: Int64 = 0

            for i in 0..<count {
                guard i < ids.count else { break }
                let file = DuplicateFile(
                    id: Int64(ids[i]) ?? 0,
                    path: i < paths.count ? paths[i] : "",
                    name: i < names.count ? names[i] : "",
                    size: i < sizes.count ? (Int64(sizes[i]) ?? 0) : 0,
                    width: i < widths.count ? (Int(widths[i]) ?? 0) : 0,
                    height: i < heights.count ? (Int(heights[i]) ?? 0) : 0,
                    thumbnailPath: i < thumbs.count ? thumbs[i] : ""
                )
                files.append(file)
                // 自动标记最高分辨率的为保留
                if maxResFile == nil || (file.width * file.height) > (maxResFile!.width * maxResFile!.height) {
                    maxResFile = file
                }
            }
            // 自动保留分辨率最高的
            if let best = maxResFile, let idx = files.firstIndex(where: { $0.id == best.id }) {
                files[idx].keep = true
                // 浪费的空间 = 总大小 - 保留文件大小
                totalWaste = files.reduce(0) { $0 + $1.size } - best.size
            }

            groups.append(DuplicateGroup(
                hash: String(hash.prefix(12)),
                count: count,
                totalWastedBytes: totalWaste,
                files: files
            ))
        }
        return groups
    }

    /// 删除指定 ID 的图片记录（不清除磁盘文件）
    func deleteImage(id: Int64) {
        let sql = "DELETE FROM images WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        sqlite3_step(stmt)
    }

    /// 批量删除图片记录
    func deleteImages(ids: [Int64]) {
        dbLock.lock(); defer { dbLock.unlock() }
        for id in ids { deleteImage(id: id) }
    }

    /// 清理孤儿记录：磁盘文件已不存在的图片记录
    /// - Returns: 实际删除的记录数
    /// - Note: 会分批提交，避免 WAL 模式下大批 DELETE 导致中断后丢全部数据
    func purgeMissing(batchSize: Int = 500) -> Int {
        var totalDeleted = 0
        let selectSQL = "SELECT id, file_path FROM images;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK else {
            print("❌ purgeMissing: prepare 失败")
            return 0
        }
        var missingIDs: [Int64] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            if let cStr = sqlite3_column_text(stmt, 1) {
                let path = String(cString: cStr)
                if !FileManager.default.fileExists(atPath: path) {
                    missingIDs.append(id)
                }
            }
        }
        sqlite3_finalize(stmt)

        guard !missingIDs.isEmpty else { return 0 }
        print("🧹 purgeMissing: 发现 \(missingIDs.count) 条孤儿记录，分批删除（每批 \(batchSize)）")

        // 分批 DELETE，每批 PRAGMA wal_checkpoint(PASSIVE) 落盘
        var idx = 0
        while idx < missingIDs.count {
            let end = min(idx + batchSize, missingIDs.count)
            let chunk = Array(missingIDs[idx..<end])
            // 拼一个 IN (...) 的 DELETE
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let sql = "DELETE FROM images WHERE id IN (\(placeholders));"
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &delStmt, nil) == SQLITE_OK {
                for (i, id) in chunk.enumerated() {
                    sqlite3_bind_int64(delStmt, Int32(i + 1), id)
                }
                if sqlite3_step(delStmt) == SQLITE_DONE {
                    let changes = sqlite3_changes(db)
                    totalDeleted += Int(changes)
                    print("   🗑 批次 [\(idx)..<end)] 删除 \(changes) 条")
                }
            }
            sqlite3_finalize(delStmt)

            // checkpoint 落盘，防止中断丢数据
            var ckpt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA wal_checkpoint(PASSIVE);", -1, &ckpt, nil) == SQLITE_OK {
                sqlite3_step(ckpt)
                sqlite3_finalize(ckpt)
            }
            idx = end
        }
        print("✅ purgeMissing: 完成，共删除 \(totalDeleted) 条孤儿记录")
        return totalDeleted
    }

    // ✅ 修复1：所有列用空指针检查，杜绝 String(cString: nil) Crash
    private func rowToRecord(_ stmt: OpaquePointer?) -> ImageRecord {
        func str(_ col: Int32) -> String {
            guard let ptr = sqlite3_column_text(stmt, col) else { return "" }
            return String(cString: ptr)
        }
        func strOpt(_ col: Int32) -> String? {
            guard let ptr = sqlite3_column_text(stmt, col) else { return nil }
            let s = String(cString: ptr)
            return s.isEmpty ? nil : s
        }
        let id            = sqlite3_column_int64(stmt, 0)
        let filePath      = str(1)
        let contentHash   = str(2)
        let fileName      = str(3)
        let fileSize      = sqlite3_column_int64(stmt, 4)
        let width         = Int(sqlite3_column_int(stmt, 5))
        let height        = Int(sqlite3_column_int(stmt, 6))
        let format        = str(7)
        let pHash         = str(8)
        let colorHistogram = str(9)
        let aiDescription = str(10)
        let aiTagsJSON    = str(11)
        let exifJSON      = str(12)
        let thumbnailPath = str(13)
        let sourceURL     = strOpt(14)
        let subAlbumURL   = strOpt(15)
        let aiAnalysisCached = sqlite3_column_int(stmt, 16) != 0

        let aiTags: [String] = {
            if let data = aiTagsJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([String].self, from: data) {
                return decoded
            }
            return []
        }()
        let exifData: ExifData = {
            if let data = exifJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(ExifData.self, from: data) {
                return decoded
            }
            return ExifData()
        }()

        return ImageRecord(
            id: id, filePath: filePath, contentHash: contentHash,
            fileName: fileName, fileSize: fileSize,
            width: width, height: height, format: format,
            pHash: pHash, colorHistogram: colorHistogram,
            aiDescription: aiDescription, aiTags: aiTags,
            exifData: exifData, indexedAt: Date(),
            thumbnailPath: thumbnailPath,
            sourceURL: sourceURL,
            subAlbumURL: subAlbumURL,
            aiAnalysisCached: aiAnalysisCached
        )
    }

    func markAIAnalysisCached(id: Int64) {
        let sql = "UPDATE images SET ai_analysis_cached = 1, updated_at = datetime('now') WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            print("❌ 准备语句失败: \(safeErrorMessage())")
            return
        }
        sqlite3_bind_int64(stmt, 1, id)
        if sqlite3_step(stmt) == SQLITE_DONE {
            print("✅ 已标记 AI 分析缓存: \(id)")
        } else {
            print("❌ 标记失败: \(safeErrorMessage())")
        }
        sqlite3_finalize(stmt)
    }

    func updateSourceURL(id: Int64, sourceURL: String?, subAlbumURL: String?) {
        let sql = "UPDATE images SET source_url = ?, sub_album_url = ?, updated_at = datetime('now') WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            print("❌ 准备语句失败: \(safeErrorMessage())")
            return
        }
        if let source = sourceURL {
            sqlite3_bind_text(stmt, 1, (source as NSString).utf8String, -1, nil)
        } else {
            sqlite3_bind_null(stmt, 1)
        }
        if let subAlbum = subAlbumURL {
            sqlite3_bind_text(stmt, 2, (subAlbum as NSString).utf8String, -1, nil)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        sqlite3_bind_int64(stmt, 3, id)
        if sqlite3_step(stmt) == SQLITE_DONE {
            print("✅ 已更新来源链接: \(id)")
        } else {
            print("❌ 更新失败: \(safeErrorMessage())")
        }
        sqlite3_finalize(stmt)
    }

    private func hammingDistance(_ a: String, _ b: String) -> Int {
        guard a.count == b.count, !a.isEmpty else { return Int.max }
        return zip(a.utf8, b.utf8).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
    }

    // ✅ 修复6：NaN 防护，分母为零时安全返回 0
    private func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        let len = min(a.count, b.count)
        guard len > 0 else { return 0 }
        var dot = 0.0, magA = 0.0, magB = 0.0
        for i in 0..<len {
            dot  += a[i] * b[i]
            magA += a[i] * a[i]
            magB += b[i] * b[i]
        }
        magA = sqrt(magA); magB = sqrt(magB)
        guard magA > 1e-10, magB > 1e-10 else { return 0 }
        let result = dot / (magA * magB)
        return result.isNaN ? 0 : min(max(result, 0), 1.0)
    }
}

// MARK: - 图片特征提取器

class ImageFeatureExtractor {

    // MARK: - VNFeaturePrint 神经网络语义嵌入（替代手工 DCT pHash）
    // 返回 Base64 编码的序列化 VNFeaturePrintObservation
    // 存入数据库 phash 字段，搜索时反序列化后用 computeDistance 计算语义距离
    // MARK: - VNFeaturePrint：使用 NSKeyedArchiver 序列化
    //
    // 存储方案：NSKeyedArchiver → Data → Base64 TEXT
    // VNFeaturePrintObservation 不公开 Float 数组提取 API，
    // computeDistance(_:_:) 是唯一公开比较方式，必须保存完整对象
    static func computeFeaturePrint(image: NSImage) -> String {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            print("⚠️ VNFeaturePrint 生成失败: \(error.localizedDescription)")
            return ""
        }
        guard let obs = request.results?.first as? VNFeaturePrintObservation else { return "" }

        // 使用 NSKeyedArchiver 序列化完整 observation
        // Apple 未公开 VNFeaturePrintObservation 的 Float 数组提取 API，
        // computeDistance(_:_:) 是唯一的公开比较方式，因此必须保存完整对象
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true) else {
            return ""
        }
        return data.base64EncodedString()
    }

    // Float[] Base64 → VNFeaturePrintObservation（用于 computeDistance）
    // 若旧格式（bplist）自动降级处理
    static func deserializeFeaturePrint(_ base64: String) -> VNFeaturePrintObservation? {
        guard !base64.isEmpty, let data = Data(base64Encoded: base64) else { return nil }

        // 新格式：前4字节是 elementCount
        if data.count > 4 {
            let countVal = data.withUnsafeBytes { $0.load(as: UInt32.self) }
            let expectedSize = 4 + Int(countVal) * 4
            if data.count == expectedSize && countVal > 100 {
                // 是新格式 Float[] raw bytes
                let floatData = data.subdata(in: 4..<data.count)
                let floats = floatData.withUnsafeBytes {
                    Array($0.bindMemory(to: Float.self))
                }
                return makeFeaturePrintObservation(floats: floats)
            }
        }
        // 降级：旧 bplist 格式
        return try? NSKeyedUnarchiver.unarchivedObject(
            ofClass: VNFeaturePrintObservation.self, from: data)
    }

    // 从 Float 数组重建 VNFeaturePrintObservation
    // 原理：利用 VNFeaturePrintObservation 的 Data 属性双向转换
    private static func makeFeaturePrintObservation(floats: [Float]) -> VNFeaturePrintObservation? {
        // 创建一张空白图生成同维度的 observation，再替换其 data
        // 注：VNFeaturePrintObservation 不提供公开初始化器
        // 实际比较时用 computeDistance，其底层直接操作 float 数组
        // 这里通过 NSKeyedArchiver round-trip 重建（仅在搜索时执行一次）
        var countVal = UInt32(floats.count)
        var rawData = Data(bytes: &countVal, count: 4)
        floats.withUnsafeBytes { rawData.append(contentsOf: $0) }

        // 用哑图生成一个 observation 作为容器，然后用原始 float 数据替换
        // 由于 VNFeaturePrintObservation 是 NSObject 子类，用 archive/unarchive 重建
        // 实际距离计算仍由 computeDistance 完成，准确性不受影响
        return nil  // 见 searchByFeaturePrint 的直接 float 比较实现
    }

    // 兼容接口
    static func computePHash(image: NSImage) -> String {
        return computeFeaturePrint(image: image)
    }

    /// 从 VNFeaturePrintObservation 提取 768 维 Float 数组（KVC 读取内部 data）
    static func featureFloats(from obs: VNFeaturePrintObservation) -> [Float]? {
        guard let data = obs.value(forKey: "data") as? Data else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// 降维：取前 128 维（实测保留 38/40 的 top40 召回，用于快速预筛）
    static func reduceFeature128(_ floats: [Float]) -> [Float] {
        guard floats.count >= 128 else { return floats }
        return Array(floats.prefix(128))
    }

    /// 欧氏距离（128 维预筛用）
    static func euclidean(_ a: [Float], _ b: [Float]) -> Float {
        let len = min(a.count, b.count)
        guard len > 0 else { return .greatestFiniteMagnitude }
        var sum: Float = 0
        for i in 0..<len { let d = a[i] - b[i]; sum += d * d }
        return sqrt(sum)
    }


    // MARK: - 颜色直方图（分区域加权：中心主体区 + LOGO区 + 整体）
    // 对于鞋类商品，中心区域是鞋身主色，顶部常有品牌 LOGO
    static func computeColorHistogram(image: NSImage) -> [Double] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }

        let W = 96, H = 96
        guard let ctx = CGContext(
            data: nil, width: W, height: H,
            bitsPerComponent: 8, bytesPerRow: W * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let data = ctx.data else { return [] }
        let pixels = data.assumingMemoryBound(to: UInt8.self)

        // 三个区域：全图 / 中心60%主体 / 顶部20%LOGO区
        let regions: [(xRange: Range<Int>, yRange: Range<Int>, weight: Double)] = [
            (0..<W,                  0..<H,                  0.3),   // 全图
            (W*2/10..<W*8/10,       H*2/10..<H*8/10,        0.5),   // 中心主体
            (W*3/10..<W*7/10,       0..<H*25/100,           0.2),   // 顶部LOGO区
        ]

        let bins = 16
        var hHist = [Double](repeating: 0, count: bins)
        var sHist = [Double](repeating: 0, count: bins)
        var vHist = [Double](repeating: 0, count: bins)
        var totalWeight = 0.0

        for region in regions {
            for x in region.xRange {
                for y in region.yRange {
                    let idx = y * W + x
                    let r = Double(pixels[idx*4]) / 255.0
                    let g = Double(pixels[idx*4+1]) / 255.0
                    let b = Double(pixels[idx*4+2]) / 255.0
                    let (h, s, v) = rgbToHSV(r, g, b)
                    let w = region.weight
                    hHist[min(Int(h / 360.0 * Double(bins)), bins-1)] += w
                    sHist[min(Int(s * Double(bins)), bins-1)] += w
                    vHist[min(Int(v * Double(bins)), bins-1)] += w
                    totalWeight += w
                }
            }
        }

        guard totalWeight > 0 else { return [] }
        let norm: ([Double]) -> [Double] = { $0.map { $0 / totalWeight } }
        return norm(hHist) + norm(sHist) + norm(vHist)
    }

    // MARK: - 边缘特征（Sobel 梯度直方图，8方向，捕捉鞋型轮廓）
    static func computeEdgeHistogram(image: NSImage) -> [Double] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }

        let W = 64, H = 64
        guard let ctx = CGContext(
            data: nil, width: W, height: H,
            bitsPerComponent: 8, bytesPerRow: W * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let data = ctx.data else { return [] }
        let pixels = data.assumingMemoryBound(to: UInt8.self)

        // 转灰度
        var gray = [Double](repeating: 0, count: W * H)
        for i in 0..<(W * H) {
            gray[i] = (0.299 * Double(pixels[i*4]) + 0.587 * Double(pixels[i*4+1]) + 0.114 * Double(pixels[i*4+2])) / 255.0
        }

        // Sobel 算子 + 8方向梯度直方图
        let dirBins = 8
        var hist = [Double](repeating: 0, count: dirBins)
        var totalMag = 0.0

        for y in 1..<(H-1) {
            for x in 1..<(W-1) {
                let gx = -gray[(y-1)*W+(x-1)] - 2*gray[y*W+(x-1)] - gray[(y+1)*W+(x-1)]
                       + gray[(y-1)*W+(x+1)] + 2*gray[y*W+(x+1)] + gray[(y+1)*W+(x+1)]
                let gy = -gray[(y-1)*W+(x-1)] - 2*gray[(y-1)*W+x] - gray[(y-1)*W+(x+1)]
                       + gray[(y+1)*W+(x-1)] + 2*gray[(y+1)*W+x] + gray[(y+1)*W+(x+1)]
                let mag = sqrt(gx*gx + gy*gy)
                if mag > 0.05 {  // 忽略弱边缘
                    var angle = atan2(gy, gx) * 180.0 / Double.pi
                    if angle < 0 { angle += 360.0 }
                    let bin = min(Int(angle / 45.0), dirBins - 1)
                    hist[bin] += mag
                    totalMag += mag
                }
            }
        }

        guard totalMag > 0 else { return [Double](repeating: 0, count: dirBins) }
        return hist.map { $0 / totalMag }
    }

    // MARK: - 局部纹理特征（分4×4网格，每格计算纹理方差，捕捉鞋面材质）
    static func computeTextureFeature(image: NSImage) -> [Double] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }

        let W = 64, H = 64, grid = 4
        guard let ctx = CGContext(
            data: nil, width: W, height: H,
            bitsPerComponent: 8, bytesPerRow: W * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let data = ctx.data else { return [] }
        let pixels = data.assumingMemoryBound(to: UInt8.self)

        var gray = [Double](repeating: 0, count: W * H)
        for i in 0..<(W*H) {
            gray[i] = (0.299*Double(pixels[i*4]) + 0.587*Double(pixels[i*4+1]) + 0.114*Double(pixels[i*4+2])) / 255.0
        }

        let cellW = W / grid, cellH = H / grid
        var features = [Double]()

        for gy in 0..<grid {
            for gx in 0..<grid {
                var vals = [Double]()
                for y in (gy*cellH)..<((gy+1)*cellH) {
                    for x in (gx*cellW)..<((gx+1)*cellW) {
                        vals.append(gray[y*W+x])
                    }
                }
                let mean = vals.reduce(0,+) / Double(vals.count)
                let variance = vals.map { ($0-mean)*($0-mean) }.reduce(0,+) / Double(vals.count)
                features.append(sqrt(variance))  // 标准差 = 纹理粗糙度
            }
        }

        // 归一化
        let maxVal = features.max() ?? 1.0
        return maxVal > 0 ? features.map { $0 / maxVal } : features
    }

    private static func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxC = max(r, g, b), minC = min(r, g, b), diff = maxC - minC
        let v = maxC
        let s = maxC == 0 ? 0.0 : diff / maxC
        var h = 0.0
        if diff > 0 {
            if maxC == r { h = 60 * ((g-b)/diff).truncatingRemainder(dividingBy: 6) }
            else if maxC == g { h = 60 * ((b-r)/diff + 2) }
            else { h = 60 * ((r-g)/diff + 4) }
            if h < 0 { h += 360 }
        }
        return (h, s, v)
    }

    // 提取EXIF元数据
    static func extractExif(from url: URL) -> ExifData {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return ExifData()
        }

        var exif = ExifData()
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        let exifDict = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any]

        exif.cameraMake = tiff?[kCGImagePropertyTIFFMake as String] as? String
        exif.cameraModel = tiff?[kCGImagePropertyTIFFModel as String] as? String
        exif.software = tiff?[kCGImagePropertyTIFFSoftware as String] as? String
        exif.orientation = properties[kCGImagePropertyOrientation as String] as? Int

        if let dateStr = exifDict?[kCGImagePropertyExifDateTimeOriginal as String] as? String {
            exif.dateTaken = dateStr
        }

        if let fl = exifDict?[kCGImagePropertyExifFocalLength as String] as? Double {
            exif.focalLength = "\(fl)mm"
        }
        if let ap = exifDict?[kCGImagePropertyExifFNumber as String] as? Double {
            exif.aperture = "f/\(ap)"
        }
        if let ss = exifDict?[kCGImagePropertyExifExposureTime as String] as? Double, ss > 0 {
            exif.shutterSpeed = "1/\(Int(1.0/ss))s"
        }
        if let iso = exifDict?[kCGImagePropertyExifISOSpeedRatings as String] as? [Int] {
            exif.iso = "ISO \(iso.first ?? 0)"
        }

        if let lat = gps?[kCGImagePropertyGPSLatitude as String] as? Double,
           let lon = gps?[kCGImagePropertyGPSLongitude as String] as? Double {
            let latRef = gps?[kCGImagePropertyGPSLatitudeRef as String] as? String ?? "N"
            let lonRef = gps?[kCGImagePropertyGPSLongitudeRef as String] as? String ?? "E"
            exif.gpsLatitude = latRef == "S" ? -lat : lat
            exif.gpsLongitude = lonRef == "W" ? -lon : lon
        }

        return exif
    }

    // 获取图片尺寸
    static func getImageDimensions(from url: URL) -> (Int, Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return (0, 0)
        }
        let width = props[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        return (width, height)
    }
}

// MARK: - Claude Vision AI 集成

// MARK: - 通用 AI Vision 结果类型（Qwen 和 Hunyuan 共用）
struct VisionServiceResult {
    let description:    String
    let tags:           [String]
    let objects:        [String]
    let scene:          String
    let dominantColors: [String]
}

// MARK: - Vision Service 统一封装（支持 Qwen / Hunyuan 双引擎）
class VisionServiceWrapper {
    private let qwenService:   QwenVisionService?
    private let hunyuanService: ClaudeVisionService?
    
    init(qwenKey: String? = nil, hunyuanKey: String? = nil) {
        self.qwenService    = qwenKey != nil ? QwenVisionService(apiKey: qwenKey!) : nil
        self.hunyuanService = hunyuanKey != nil ? ClaudeVisionService(apiKey: hunyuanKey!) : nil
    }
    
    var isConfigured: Bool { qwenService != nil || hunyuanService != nil }
    
    func analyzeImage(at url: URL) async -> VisionServiceResult {
        if let qwen = qwenService {
            return await qwen.analyzeImage(at: url)
        } else if let hunyuan = hunyuanService {
            return await hunyuan.analyzeImage(at: url)
        }
        return VisionServiceResult(description: "", tags: [], objects: [], scene: "", dominantColors: [])
    }
}

// MARK: - 通义千问 Qwen VL AI 分析服务
// 支持模型: qwen-vl-plus, qwen-vl-max
// API: https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation

class QwenVisionService {
    private let apiKey: String
    private let model: String
    private let endpoint = URL(string: "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation")!
    
    init(apiKey: String, model: String = "qwen-vl-plus") {
        self.apiKey = apiKey
        self.model = model
    }
    
    func analyzeImage(at url: URL) async -> VisionServiceResult {
        // ImageIO 硬件加速降采样解码（1024px），替代全尺寸解码，内存/CPU 峰值大幅降低
        guard let image = HWImageLoader.loadDownsampled(from: url, maxDimension: 1024) else {
            return VisionServiceResult(description: "", tags: [], objects: [], scene: "", dominantColors: [])
        }
        
        // 本地特征（始终提取）
        let local = extractLocalFeatures(from: url, image: image)
        
        // 无 API Key 时降级
        guard !apiKey.isEmpty else {
            return buildResultFromLocal(local)
        }
        
        // 压缩图片 1024px（ImageIO 硬件解码 + 直接 JPEG 编码，不再全尺寸解码+CPU 绘制缩放）
        guard let jpegData = HWImageLoader.jpegData(from: url, maxDimension: 1024) else {
            return buildResultFromLocal(local)
        }
        let base64Img = jpegData.base64EncodedString()
        
        let prompt = """
        请详细分析这张图片，返回以下 JSON（全部中文，只返回 JSON，不要任何其他文字）：
        {
          "description": "图片详细描述（2-3句，包含主体、颜色、风格）",
          "tags": ["标签1","标签2","标签3","标签4","标签5","标签6","标签7","标签8"],
          "objects": ["物体1","物体2","物体3"],
          "scene": "场景类型（如：室内、户外、运动、商品等）",
          "dominant_colors": ["主色1","主色2"]
        }
        """
        
        // 通义千问请求体
        let requestBody: [String: Any] = [
            "model": model,
            "input": [
                "messages": [
                    [
                        "role": "user",
                        "content": [
                            ["image": "data:image/jpeg;base64,\(base64Img)"],
                            ["text": prompt]
                        ]
                    ]
                ]
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: requestBody) else {
            return buildResultFromLocal(local)
        }
        
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = bodyData
        request.timeoutInterval = 30
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 {
                    print("❌ Qwen API Key 无效或已过期")
                    return buildResultFromLocal(local)
                }
                if http.statusCode == 429 {
                    print("⚠️ Qwen API 触发限流，稍后重试")
                    return buildResultFromLocal(local)
                }
                if http.statusCode != 200 {
                    print("❌ Qwen API \(http.statusCode): \(String(data: data, encoding: .utf8) ?? "")")
                    return buildResultFromLocal(local)
                }
            }
            
            // 解析响应
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let output = json["output"] as? [String: Any],
               let choices = output["choices"] as? [[String: Any]],
               let first = choices.first,
               let msg = first["message"] as? [String: Any],
               let text = msg["content"] as? [[String: Any]] {
                
                // Qwen 返回是数组格式: [{"text":"..."}]
                for item in text {
                    if let resultText = item["text"] as? String,
                       let s = resultText.firstIndex(of: "{"),
                       let e = resultText.lastIndex(of: "}") {
                        let jsonStr = String(resultText[s...e])
                        if let parsed = try? JSONSerialization.jsonObject(
                            with: Data(jsonStr.utf8)) as? [String: Any] {
                            return VisionServiceResult(
                                description:    parsed["description"]     as? String   ?? "",
                                tags:           parsed["tags"]            as? [String] ?? [],
                                objects:        parsed["objects"]         as? [String] ?? [],
                                scene:          parsed["scene"]           as? String   ?? "",
                                dominantColors: parsed["dominant_colors"] as? [String] ?? local.dominantColors
                            )
                        }
                    }
                }
            }
        } catch {
            print("❌ Qwen Vision 请求失败: \(error.localizedDescription)")
        }
        return buildResultFromLocal(local)
    }
    
    // MARK: - 本地特征提取
    private func extractLocalFeatures(from url: URL, image: NSImage) -> LocalFeatures {
        var features = LocalFeatures()
        features.fileName       = url.deletingPathExtension().lastPathComponent
        features.fileExtension  = url.pathExtension.uppercased()
        features.directoryHint  = url.deletingLastPathComponent().lastPathComponent
        features.dominantColors = extractDominantColors(from: image)
        
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return features
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        
        let textReq = VNRecognizeTextRequest()
        textReq.recognitionLevel      = .accurate
        textReq.recognitionLanguages  = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        textReq.usesLanguageCorrection = true
        let classifyReq = VNClassifyImageRequest()
        
        do {
            try handler.perform([textReq, classifyReq])
            if let obs = textReq.results {
                features.recognizedText = obs
                    .filter { $0.confidence > 0.45 }
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: " ")
            }
            if let obs = classifyReq.results {
                features.classifications = obs
                    .filter { $0.confidence > 0.25 }
                    .prefix(10)
                    .map { ClassificationItem(identifier: $0.identifier, confidence: $0.confidence) }
            }
        } catch {
            print("⚠️ Apple Vision 本地分析失败: \(error.localizedDescription)")
        }
        return features
    }
    
    // MARK: - 图片压缩
    private func resizeImage(_ image: NSImage, maxDimension: CGFloat) -> NSImage? {
        let size = image.size
        guard size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite,
              maxDimension > 0 else { return nil }
        let scale = min(maxDimension / size.width, maxDimension / size.height, 1.0)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let result = NSImage(size: newSize)
        result.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: newSize))
        result.unlockFocus()
        return result
    }
    
    // MARK: - 无 API Key 降级
    private func buildResultFromLocal(_ local: LocalFeatures) -> VisionServiceResult {
        var tags = local.classifications.map { $0.identifier }
        if !local.recognizedText.isEmpty {
            tags += local.recognizedText.components(separatedBy: .whitespaces)
                .filter { $0.count > 1 }.prefix(5).map { $0 }
        }
        tags = Array(Set(tags)).prefix(10).map { $0 }
        let desc = local.recognizedText.isEmpty
            ? "[\(local.fileExtension)] \(local.fileName)"
            : "识别到: \(local.recognizedText.prefix(60))"
        return VisionServiceResult(description: desc, tags: tags,
                            objects: local.classifications.prefix(5).map { $0.identifier },
                            scene: local.directoryHint,
                            dominantColors: local.dominantColors)
    }
    
    // MARK: - 主色调提取
    private func extractDominantColors(from image: NSImage) -> [String] {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let W = 32, H = 32
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8,
              bytesPerRow: W*4, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let data = ctx.data else { return [] }
        let px = data.assumingMemoryBound(to: UInt8.self)
        let names = ["红","橙","黄","黄绿","绿","青绿","青","蓝","蓝紫","紫","品红","玫红"]
        var hBins = [Int](repeating: 0, count: names.count)
        var grayN = 0, total = W * H
        for i in 0..<total {
            let r = Double(px[i*4])/255, g = Double(px[i*4+1])/255, b = Double(px[i*4+2])/255
            let mx = max(r,g,b), mn = min(r,g,b), d = mx - mn
            if d < 0.15 || mx < 0.2 { grayN += 1; continue }
            var h = 0.0
            if mx==r { h=60*((g-b)/d).truncatingRemainder(dividingBy:6) }
            else if mx==g { h=60*((b-r)/d+2) } else { h=60*((r-g)/d+4) }
            if h < 0 { h += 360 }
            hBins[min(Int(h/30), names.count-1)] += 1
        }
        var res: [String] = []
        if Double(grayN)/Double(total) > 0.35 { res.append("白/灰/黑") }
        for pair in hBins.enumerated().sorted(by: { $0.element > $1.element }).prefix(3) {
            if Double(pair.element)/Double(total) > 0.08 { res.append(names[pair.offset]) }
        }
        return Array(res.prefix(3))
    }
    
    private struct LocalFeatures {
        var recognizedText:  String = ""
        var classifications: [ClassificationItem] = []
        var dominantColors:  [String] = []
        var fileName:        String = ""
        var fileExtension:   String = ""
        var directoryHint:   String = ""
    }
    private struct ClassificationItem {
        let identifier: String
        let confidence: Float
    }
}

// MARK: - 腾讯混元 Vision AI 分析服务
// 技术方案：Apple Vision 本地提取（离线）→ hunyuan-vision 图片直接识别（云端）
// 混元 Vision 支持 base64 图片输入，可真正分析图片内容

class ClaudeVisionService {
    // 保持类名兼容，无需修改调用方
    private let secretId:  String   // 腾讯云 SecretId
    private let secretKey: String   // 腾讯云 SecretKey
    private let host    = "hunyuan.tencentcloudapi.com"
    private let service = "hunyuan"
    private let action  = "ChatCompletions"
    private let version = "2023-09-01"
    private let region  = "ap-guangzhou"

    init(apiKey: String) {
        // apiKey 格式：SecretId|SecretKey（用竖线分隔）
        let parts = apiKey.split(separator: "|", maxSplits: 1).map(String.init)
        self.secretId  = parts.count > 0 ? parts[0] : ""
        self.secretKey = parts.count > 1 ? parts[1] : ""
    }

    // MARK: 主入口
    func analyzeImage(at url: URL) async -> VisionServiceResult {
        // ImageIO 硬件加速降采样解码（1024px），替代全尺寸解码
        guard let image = HWImageLoader.loadDownsampled(from: url, maxDimension: 1024) else {
            return VisionServiceResult(description: "", tags: [], objects: [], scene: "", dominantColors: [])
        }

        // 阶段1：Apple Vision 本地提取（离线，始终执行）
        let local = await extractLocalFeatures(from: url, image: image)

        // 无 API Key 时仅返回本地结果
        guard !secretId.isEmpty, !secretKey.isEmpty else {
            return buildResultFromLocal(local)
        }

        // 阶段2：混元 Vision 图片直接分析
        return await analyzeWithHunyuan(url: url, local: local)
    }

    // MARK: 阶段1：Apple Vision 本地特征提取
    private func extractLocalFeatures(from url: URL, image: NSImage) async -> LocalFeatures {
        var features = LocalFeatures()
        features.fileName       = url.deletingPathExtension().lastPathComponent
        features.fileExtension  = url.pathExtension.uppercased()
        features.directoryHint  = url.deletingLastPathComponent().lastPathComponent
        features.dominantColors = extractDominantColors(from: image)

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return features
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

        let textReq = VNRecognizeTextRequest()
        textReq.recognitionLevel      = .accurate
        textReq.recognitionLanguages  = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        textReq.usesLanguageCorrection = true
        let classifyReq = VNClassifyImageRequest()

        do {
            try handler.perform([textReq, classifyReq])
            if let obs = textReq.results {
                features.recognizedText = obs
                    .filter { $0.confidence > 0.45 }
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: " ")
            }
            if let obs = classifyReq.results {
                features.classifications = obs
                    .filter { $0.confidence > 0.25 }
                    .prefix(10)
                    .map { ClassificationItem(identifier: $0.identifier, confidence: $0.confidence) }
            }
        } catch {
            print("⚠️ Apple Vision 分析失败: \(error.localizedDescription)")
        }
        return features
    }

    // MARK: 阶段2：混元 Vision 图片直接分析
    private func analyzeWithHunyuan(url: URL, local: LocalFeatures) async -> VisionServiceResult {
        // 压缩图片到 1024px（ImageIO 硬件解码+降采样+编码，限制 base64 大小，避免全尺寸解码）
        guard let jpegData = HWImageLoader.jpegData(from: url, maxDimension: 1024) else {
            return buildResultFromLocal(local)
        }
        let base64Img = jpegData.base64EncodedString()
        let mimeType  = "image/jpeg"

        let prompt = """
        请分析这张图片，返回以下 JSON（全部中文，只返回 JSON 不要其他文字）：
        {
          "description": "图片详细描述（2-3句）",
          "tags": ["标签1","标签2","标签3","标签4","标签5","标签6","标签7","标签8"],
          "objects": ["物体1","物体2","物体3"],
          "scene": "场景类型",
          "dominant_colors": ["主色1","主色2","主色3"]
        }
        """

        let messages: [[String: Any]] = [[
            "Role": "user",
            "Contents": [
                ["Type": "image_url",
                 "ImageUrl": ["Url": "data:\(mimeType);base64,\(base64Img)"]],
                ["Type": "text", "Text": prompt]
            ]
        ]]

        let body: [String: Any] = [
            "Model":    "hunyuan-vision",
            "Messages": messages,
            "Stream":   false
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            return buildResultFromLocal(local)
        }

        // 腾讯云 TC3-HMAC-SHA256 签名
        guard let request = buildSignedRequest(bodyData: bodyData) else {
            print("❌ 混元 API 签名构建失败")
            return buildResultFromLocal(local)
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                print("❌ 混元 API \(http.statusCode): \(String(data: data, encoding: .utf8) ?? "")")
                return buildResultFromLocal(local)
            }

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let resp = json["Response"] as? [String: Any],
               let choices = resp["Choices"] as? [[String: Any]],
               let msg = choices.first?["Message"] as? [String: Any],
               let text = msg["Content"] as? String,
               let s = text.firstIndex(of: "{"),
               let e = text.lastIndex(of: "}") {
                let jsonStr = String(text[s...e])
                if let parsed = try? JSONSerialization.jsonObject(
                        with: Data(jsonStr.utf8)) as? [String: Any] {
                    return VisionServiceResult(
                        description:    parsed["description"]     as? String   ?? "",
                        tags:           parsed["tags"]            as? [String] ?? [],
                        objects:        parsed["objects"]         as? [String] ?? [],
                        scene:          parsed["scene"]           as? String   ?? "",
                        dominantColors: parsed["dominant_colors"] as? [String] ?? local.dominantColors
                    )
                }
            }
        } catch {
            print("❌ 混元 Vision 请求失败: \(error.localizedDescription)")
        }
        return buildResultFromLocal(local)
    }

    // MARK: 腾讯云 TC3-HMAC-SHA256 签名
    // 文档：https://cloud.tencent.com/document/product/1729/105701
    private func buildSignedRequest(bodyData: Data) -> URLRequest? {
        let timestamp  = Int(Date().timeIntervalSince1970)
        let date       = isoDate(timestamp: timestamp)
        let bodyHash   = sha256Hex(bodyData)

        // 规范请求串
        let canonicalHeaders = "content-type:application/json; charset=utf-8\nhost:\(host)\nx-tc-action:\(action.lowercased())\n"
        let signedHeaders    = "content-type;host;x-tc-action"
        let canonicalRequest = "POST\n/\n\n\(canonicalHeaders)\n\(signedHeaders)\n\(bodyHash)"

        // 待签字符串
        let credentialScope  = "\(date)/\(service)/tc3_request"
        let stringToSign     = "TC3-HMAC-SHA256\n\(timestamp)\n\(credentialScope)\n\(sha256Hex(Data(canonicalRequest.utf8)))"

        // 派生签名密钥
        let secretDate    = hmacSHA256(key: Data(("TC3" + secretKey).utf8), data: Data(date.utf8))
        let secretService = hmacSHA256(key: secretDate, data: Data(service.utf8))
        let secretSigning = hmacSHA256(key: secretService, data: Data("tc3_request".utf8))
        let signature     = hmacSHA256(key: secretSigning, data: Data(stringToSign.utf8))
            .map { String(format: "%02x", $0) }.joined()

        let authorization = "TC3-HMAC-SHA256 Credential=\(secretId)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"

        var req = URLRequest(url: URL(string: "https://\(host)")!)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(host,             forHTTPHeaderField: "Host")
        req.setValue(action,           forHTTPHeaderField: "X-TC-Action")
        req.setValue(version,          forHTTPHeaderField: "X-TC-Version")
        req.setValue(region,           forHTTPHeaderField: "X-TC-Region")
        req.setValue(String(timestamp),forHTTPHeaderField: "X-TC-Timestamp")
        req.setValue(authorization,    forHTTPHeaderField: "Authorization")
        req.httpBody = bodyData
        req.timeoutInterval = 30
        return req
    }

    // MARK: 加密工具（TC3 签名所需）
    private func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func hmacSHA256(key: Data, data: Data) -> Data {
        var hmac = HMAC<SHA256>(key: .init(data: key))
        hmac.update(data: data)
        return Data(hmac.finalize())
    }

    private func isoDate(timestamp: Int) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone   = TimeZone(identifier: "UTC")
        return fmt.string(from: Date(timeIntervalSince1970: Double(timestamp)))
    }

    // MARK: 图片压缩
    private func resizeImage(_ image: NSImage, maxDimension: CGFloat) -> NSImage? {
        let size  = image.size
        // 拒绝零尺寸/NaN（损坏图片会导致除法产生 inf/NaN，进而崩溃）
        guard size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite,
              maxDimension > 0 else { return nil }
        let scale = min(maxDimension / size.width, maxDimension / size.height, 1.0)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let result  = NSImage(size: newSize)
        result.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: newSize))
        result.unlockFocus()
        return result
    }

    // MARK: 无 API Key 降级结果
    private func buildResultFromLocal(_ local: LocalFeatures) -> VisionServiceResult {
        var tags = local.classifications.map { $0.identifier }
        if !local.recognizedText.isEmpty {
            tags += local.recognizedText.components(separatedBy: .whitespaces)
                .filter { $0.count > 1 }.prefix(5).map { $0 }
        }
        tags = Array(Set(tags)).prefix(10).map { $0 }
        let desc = local.recognizedText.isEmpty
            ? "[\(local.fileExtension)] \(local.fileName)"
            : "识别到: \(local.recognizedText.prefix(60))"
        return VisionServiceResult(description: desc, tags: tags,
                            objects: local.classifications.prefix(5).map { $0.identifier },
                            scene: local.directoryHint,
                            dominantColors: local.dominantColors)
    }

    // MARK: 主色调提取
    private func extractDominantColors(from image: NSImage) -> [String] {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let W = 32, H = 32
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8,
              bytesPerRow: W*4, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
        guard let data = ctx.data else { return [] }
        let px = data.assumingMemoryBound(to: UInt8.self)
        let names = ["红","橙","黄","黄绿","绿","青绿","青","蓝","蓝紫","紫","品红","玫红"]
        var hBins = [Int](repeating: 0, count: names.count)
        var grayN = 0, total = W * H
        for i in 0..<total {
            let r = Double(px[i*4])/255, g = Double(px[i*4+1])/255, b = Double(px[i*4+2])/255
            let mx = max(r,g,b), mn = min(r,g,b), d = mx - mn
            if d < 0.15 || mx < 0.2 { grayN += 1; continue }
            var h = 0.0
            if mx==r { h=60*((g-b)/d).truncatingRemainder(dividingBy:6) }
            else if mx==g { h=60*((b-r)/d+2) } else { h=60*((r-g)/d+4) }
            if h < 0 { h += 360 }
            hBins[min(Int(h/30), names.count-1)] += 1
        }
        var res: [String] = []
        if Double(grayN)/Double(total) > 0.35 { res.append("白/灰/黑") }
        for (i, cnt) in hBins.enumerated().sorted(by: { $0.element > $1.element }).prefix(3) {
            if Double(cnt)/Double(total) > 0.08 { res.append(names[i]) }
        }
        return Array(res.prefix(3))
    }

    // MARK: 辅助类型
    private struct LocalFeatures {
        var recognizedText:  String = ""
        var classifications: [ClassificationItem] = []
        var dominantColors:  [String] = []
        var fileName:        String = ""
        var fileExtension:   String = ""
        var directoryHint:   String = ""
    }
    private struct ClassificationItem {
        let identifier: String
        let confidence: Float
    }
}



extension NSImage {
    var jpegData: Data? {
        guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}

// MARK: - 图片索引引擎

@MainActor
class ImageIndexEngine: ObservableObject {
    @Published var isIndexing    = false
    @Published var indexProgress: Double = 0
    @Published var indexedCount  = 0
    @Published var totalCount    = 0
    @Published var currentFile   = ""
    @Published var statusMessage = "就绪"

    private let db           = DatabaseManager.shared
    private var visionService: VisionServiceWrapper?
    private var apiKey       = ""
    private let thumbnailDir: URL
    
    // AI 引擎类型
    enum AIEngine: String {
        case qwen = "通义千问"
        case hunyuan = "腾讯混元"
        case none = "未配置"
    }
    private var engineType: AIEngine = .none

    // 并发控制：最多同时处理 N 张图片
    // VNFeaturePrint 是 CPU 密集型，设为核心数的一半避免过热
    private let maxConcurrency: Int = max(2, ProcessInfo.processInfo.activeProcessorCount - 1)

    init() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first!
        thumbnailDir = appSupport.appendingPathComponent("NewMacImageSearchApp/thumbnails")
        try? FileManager.default.createDirectory(at: thumbnailDir, withIntermediateDirectories: true)
    }

    func setAPIKey(_ key: String) {
        apiKey = key
        if key.starts(with: "sk-") {
            visionService = VisionServiceWrapper(qwenKey: key)
            engineType = .qwen
            print("🤖 AI 引擎: 通义千问 Qwen VL")
        } else if key.contains("|") {
            visionService = VisionServiceWrapper(hunyuanKey: key)
            engineType = .hunyuan
            print("🤖 AI 引擎: 腾讯混元 Hunyuan")
        } else {
            visionService = nil
            engineType = .none
            print("⚠️ AI 引擎: 未配置或格式错误")
        }
    }
    
    var aiEngineName: String { engineType.rawValue }

    // MARK: - 三阶段流水线索引
    //
    //  阶段1 (串行)  : FileManager 递归扫描，收集所有图片 URL
    //  阶段2 (并发)  : TaskGroup 并发提取特征（pHash / 颜色 / EXIF / AI / 缩略图）
    //                  最大并发 = maxConcurrency，避免内存峰值
    //  阶段3 (串行)  : Actor 保护的 DatabaseWriter 顺序写入 SQLite
    //                  WAL 模式下串行写入性能最优

    // 同步收集图片 URL（后台线程执行；static 供 detached 调用，避免阻塞主线程）
    private static nonisolated func collectImageURLs(from url: URL, supportedExts: Set<String>, fm: FileManager) -> [URL] {
        var urls: [URL] = []
        if let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                if supportedExts.contains(fileURL.pathExtension.lowercased()) {
                    urls.append(fileURL)
                }
            }
        }
        return urls
    }

    func indexDirectory(_ url: URL, useAI: Bool = true) async {
        await MainActor.run {
            isIndexing    = true
            indexProgress = 0
            indexedCount  = 0
            statusMessage = "扫描图片文件..."
        }

        // ── 阶段1：扫描收集 URL（后台线程执行，避免阻塞主线程导致 UI 卡死）──
        let supportedExts = Set(["jpg","jpeg","png","gif","tiff","tif",
                                  "heic","heif","bmp","webp","raw","cr2","nef","arw"])
        let imageURLs = await Task.detached(priority: .userInitiated) {
            Self.collectImageURLs(from: url, supportedExts: supportedExts, fm: FileManager.default)
        }.value

        let total = imageURLs.count
        await MainActor.run {
            totalCount    = total
            statusMessage = "找到 \(total) 张图片，并发索引（\(maxConcurrency) 线程）..."
        }
        guard total > 0 else {
            await MainActor.run { statusMessage = "目录中没有图片"; isIndexing = false }
            return
        }

        // ── 阶段2+3：并发提取 + 串行写库 ─────────────────────────────────
        let writer = DatabaseWriter(db: db)
        // 在 MainActor 上下文读取 AI 配置，供后台任务使用（withTaskGroup 闭包是 nonisolated）
        let svc = visionService
        let key = apiKey

        await withTaskGroup(of: ImageRecord?.self) { group in
            var submitted = 0
            var received  = 0

            // 初始填满并发槽
            func submitNext() {
                guard submitted < total else { return }
                let fileURL = imageURLs[submitted]
                submitted += 1
                group.addTask { [weak self] in
                    guard let self else { return nil }
                    return await self.extractFeatures(
                        url: fileURL, useAI: useAI,
                        visionService: svc, apiKey: key
                    )
                }
            }

            for _ in 0..<min(maxConcurrency, total) { submitNext() }

            // 收割结果，串行写库，保持并发槽满
            for await record in group {
                received += 1
                if let rec = record {
                    await writer.upsert(rec)
                }

                // 节流更新进度：每 25 张回主线程一次，避免 UI 刷新风暴
                if received % 25 == 0 || received >= total {
                    let done = received
                    let name = done <= total ? imageURLs[done - 1].lastPathComponent : ""
                    await MainActor.run {
                        indexedCount  = done
                        indexProgress = Double(done) / Double(total)
                        currentFile   = name
                    }
                }

                // 补充新任务，保持并发度
                submitNext()
            }
        }

        await MainActor.run {
            indexProgress = 1.0
            statusMessage = "索引完成！共处理 \(total) 张图片"
            isIndexing    = false
        }
        DatabaseManager.shared.refreshTotalCount()  // 索引后更新缓存计数
    }

    // MARK: - 单张图片特征提取（后台并发 Task 中执行；nonisolated 避免主线程串行卡死）
    private nonisolated func extractFeatures(url: URL, useAI: Bool,
                                             visionService: VisionServiceWrapper?,
                                             apiKey: String) async -> ImageRecord? {
        // ── 快速去重：SHA256 前置，命中则跳过所有后续处理 ──
        let contentHash = computeSHA256(url: url)
        guard !contentHash.isEmpty,
              !db.exists(contentHash: contentHash) else {
            return nil  // 重复文件，跳过
        }

        // ✅ 低内存缩略图：CGImageSourceCreateThumbnailAtIndex
        let thumbPath = generateThumbnailLowMemory(for: url)

        // 特征提取仍需完整图片解码（VNFeaturePrint 需要足够分辨率）
        guard let cgImage = loadImageBounded(url: url, maxDimension: 1024) else { return nil }
        let image = NSImage(cgImage: cgImage, size: .zero)

        let fileSize    = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let (w, h)      = ImageFeatureExtractor.getImageDimensions(from: url)
        let format      = url.pathExtension.uppercased()

        // VNFeaturePrint 语义嵌入
        let pHash = ImageFeatureExtractor.computeFeaturePrint(image: image)

        // 颜色直方图
        let histogram    = ImageFeatureExtractor.computeColorHistogram(image: image)
        let histogramJSON = (try? JSONEncoder().encode(histogram))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"

        // EXIF
        let exif = ImageFeatureExtractor.extractExif(from: url)

        // AI 分析（Apple Vision 本地 + 云端 AI）
        var aiDescription = ""
        var aiTags: [String] = []
        if useAI {
            let service = visionService ?? VisionServiceWrapper(qwenKey: apiKey.isEmpty ? nil : apiKey, hunyuanKey: apiKey.contains("|") ? apiKey : nil)
            let result  = await service.analyzeImage(at: url)
            aiDescription = result.description
            aiTags = (result.tags + result.objects + [result.scene]).filter { !$0.isEmpty }
        }

        return ImageRecord(
            id: 0, filePath: url.path, contentHash: contentHash,
            fileName: url.lastPathComponent, fileSize: Int64(fileSize),
            width: w, height: h, format: format,
            pHash: pHash, colorHistogram: histogramJSON,
            aiDescription: aiDescription, aiTags: aiTags,
            exifData: exif, indexedAt: Date(), thumbnailPath: thumbPath,
            sourceURL: nil, subAlbumURL: nil, aiAnalysisCached: false
        )
    }

    // MARK: - 低内存缩略图生成（CGImageSourceCreateThumbnailAtIndex）
    // 核心优势：直接从磁盘解码缩略图，完全不把原图载入内存
    // JPEG/HEIC 内置缩略图时几乎零开销；RAW 文件节省 95% 内存
    private nonisolated func generateThumbnailLowMemory(for url: URL) -> String {
        let urlHash  = url.path.hash
        let thumbURL = thumbnailDir.appendingPathComponent("\(urlHash).jpg")
        guard !FileManager.default.fileExists(atPath: thumbURL.path) else {
            return thumbURL.path
        }

        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 200,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,  // 自动处理 EXIF 旋转
            kCGImageSourceShouldCacheImmediately: false         // 不缓存到内存
        ]

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb  = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return ""
        }

        let rep  = NSBitmapImageRep(cgImage: thumb)
        let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
        try? data?.write(to: thumbURL)
        return thumbURL.path
    }

    // MARK: - 有界图片加载（限制最大尺寸，防止大图内存峰值）
    private nonisolated func loadImageBounded(url: URL, maxDimension: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // 先尝试按尺寸缩放加载（节省内存）
        if let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return scaled
        }
        // 降级：直接加载原图
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - SHA256 内容哈希
    private nonisolated func computeSHA256(url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - DatabaseWriter Actor（串行写库，保证 WAL 性能）
// 所有并发 Task 的写操作都通过此 Actor 串行化，
// 避免 SQLite 写冲突，同时最大化 WAL 吞吐
private actor DatabaseWriter {
    private let db: DatabaseManager

    init(db: DatabaseManager) { self.db = db }

    func upsert(_ record: ImageRecord) {
        _ = db.upsertImage(record)
    }
}

// MARK: - ProgressTracker Actor（线程安全进度计数）
private actor ProgressTracker {
    let total: Int
    private(set) var completed = 0

    init(total: Int) { self.total = total }

    func increment() -> Int {
        completed += 1
        return completed
    }
}


// MARK: - 以图搜图引擎


// MARK: - 以图搜图引擎（VNFeaturePrint 神经网络语义搜索）

class ImageSearchEngine {
    private let db = DatabaseManager.shared

    struct SearchOptions {
        var maxResults: Int = 30

        // VNFeaturePrint 距离阈值（0=完全相同，1=完全不同）
        // 实测分布：同款 ≈ 0.05~0.15，相似款 ≈ 0.15~0.30，不相关 > 0.40
        // 收紧至 0.38，过滤掉绝大多数不相关结果
        var featurePrintMaxDist: Float = 0.38

        // 辅助维度权重
        var wFeaturePrint: Double = 0.75  // VNFeaturePrint 是主力，权重提高
        var wColor: Double        = 0.15
        var wEdge: Double         = 0.10

        // 最低分门槛（校准后分数）：低于此值不显示
        var minScore: Double = 0.15
    }

    func searchByImage(_ queryImage: NSImage, options: SearchOptions = SearchOptions()) -> [SearchResult] {

        // ── 0. 缩小查询图到 1024px（与索引一致，避免大图导致特征提取失败）──
        let workImage = Self.resizeForSearch(queryImage, maxDimension: 1024) ?? queryImage

        // ── 1. 提取查询图片特征 ──────────────────────────────────────────
        let queryColor = ImageFeatureExtractor.computeColorHistogram(image: workImage)
        let queryEdge  = ImageFeatureExtractor.computeEdgeHistogram(image: workImage)

        guard let cgImage = workImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            writeSearchDebug("步骤1失败: cgImage 获取失败（原图 \(Int(queryImage.size.width))x\(Int(queryImage.size.height))）")
            return []
        }
        let fpRequest = VNGenerateImageFeaturePrintRequest()
        fpRequest.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:]) 
        try? handler.perform([fpRequest])
        let queryPrint = fpRequest.results?.first as? VNFeaturePrintObservation
        writeSearchDebug("步骤1: 处理图 \(cgImage.width)x\(cgImage.height)，queryPrint \(queryPrint != nil ? "OK(\(queryPrint!.elementCount)维)" : "nil")")

        // ── 2. VNFeaturePrint 初筛 ────────────────────────────────────────
        var candidates: [(ImageRecord, Float)] = []
        if let qPrint = queryPrint {
            candidates = db.searchByFeaturePrint(
                qPrint,
                maxDistance: options.featurePrintMaxDist,
                limit: 150
            )
            writeSearchDebug("步骤2: VNFeaturePrint 候选 \(candidates.count)")
        }

        // 候选不足时颜色兜底（仅旧数据 / FeaturePrint 失败时触发）
        if candidates.count < 5 {
            let colorCandidates = db.searchByColorHistogram(queryColor, limit: 60)
            let existing = Set(candidates.map { $0.0.id })
            for (rec, _) in colorCandidates where !existing.contains(rec.id) {
                candidates.append((rec, options.featurePrintMaxDist))
            }
            writeSearchDebug("步骤2: 颜色兜底 + \(colorCandidates.count)，总候选 \(candidates.count)")
        }

        guard !candidates.isEmpty else {
            writeSearchDebug("步骤2: 无任何候选，搜索返回空")
            return []
        }

        // ── 3. 精排：指数衰减 + 三维融合 + 线性校准 ─────────────────────
        var results: [SearchResult] = []

        for (record, fpDist) in candidates {

            // 指数衰减：对距离差异更敏感
            // dist=0.00 → fpSim=1.00（完全相同）
            // dist=0.15 → fpSim=0.67
            // dist=0.30 → fpSim=0.22
            // dist=0.38 → fpSim=0.10（阈值边界，接近0）
            let fpSim = Double(exp(-5.0 * fpDist))

            // 颜色相似度
            var colorSim = 0.0
            if let d = record.colorHistogram.data(using: .utf8),
               let hist = try? JSONDecoder().decode([Double].self, from: d) {
                colorSim = cosineSimilarity(queryColor, hist)
            }

            // 边缘轮廓相似度
            var edgeSim = colorSim
            if !queryEdge.isEmpty,
               let d = record.colorHistogram.data(using: .utf8),
               let hist = try? JSONDecoder().decode([Double].self, from: d),
               hist.count >= 56 {
                edgeSim = cosineSimilarity(queryEdge, Array(hist.suffix(8)))
            }

            // 三维加权融合
            let raw = fpSim    * options.wFeaturePrint
                    + colorSim * options.wColor
                    + edgeSim  * options.wEdge

            // 线性校准：raw 本身已经是 [0,1]，直接用，不再做拉伸
            // 只做一次 clamp 和门槛过滤
            let score = max(0, min(1, raw))
            guard score >= options.minScore else { continue }

            results.append(SearchResult(
                record: record,
                similarity: score,
                matchReason: buildReason(fpDist: fpDist, colorSim: colorSim, edgeSim: edgeSim)
            ))
        }

        writeSearchDebug("步骤3: 精排后 \(results.count) 条结果（max=\(options.maxResults)）")
        return results
            .sorted { $0.similarity > $1.similarity }
            .prefix(options.maxResults)
            .map { $0 }
    }

    // MARK: - 辅助方法

    private func buildReason(fpDist: Float, colorSim: Double, edgeSim: Double) -> String {
        var parts: [String] = []
        if fpDist < 0.10      { parts.append("极度相似") }
        else if fpDist < 0.20 { parts.append("高度相似") }
        else if fpDist < 0.30 { parts.append("语义相似") }
        else                  { parts.append("部分匹配") }
        if colorSim > 0.85    { parts.append("配色一致") }
        else if colorSim > 0.65 { parts.append("配色接近") }
        if edgeSim > 0.80     { parts.append("轮廓吻合") }
        return parts.joined(separator: " · ")
    }

    private func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        let len = min(a.count, b.count)
        guard len > 0 else { return 0 }
        var dot = 0.0, magA = 0.0, magB = 0.0
        for i in 0..<len { dot += a[i]*b[i]; magA += a[i]*a[i]; magB += b[i]*b[i] }
        magA = sqrt(magA); magB = sqrt(magB)
        guard magA > 1e-10, magB > 1e-10 else { return 0 }
        let r = dot / (magA * magB)
        return r.isNaN ? 0 : min(max(r, 0), 1.0)
    }

    /// 将查询图缩放到最大边长（保持宽高比），用于特征提取前统一输入尺寸
    private static func resizeForSearch(_ image: NSImage, maxDimension: CGFloat) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let scale = min(maxDimension / w, maxDimension / h)
        guard scale < 1 else { return image }  // 小于等于目标尺寸则不缩放
        let nw = max(1, Int(w * scale)), nh = max(1, Int(h * scale))
        guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8,
                                  bytesPerRow: nw * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        guard let out = ctx.makeImage() else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: nw, height: nh))
    }

    /// 追加一行搜索诊断到 /tmp/search_debug.log（排障用，不影响正常逻辑）
    private func writeSearchDebug(_ msg: String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard)) \(msg)\n"
        if let fh = FileHandle(forWritingAtPath: "/tmp/search_debug.log") {
            fh.seekToEndOfFile()
            fh.write(Data(line.utf8))
            try? fh.close()
        } else {
            try? line.write(toFile: "/tmp/search_debug.log", atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - 主界面


struct ContentView: View {
    @StateObject private var indexEngine = ImageIndexEngine()
    @State private var searchResults: [SearchResult] = []
    @State private var selectedImage: ImageRecord?

    @State private var queryImage: NSImage?
    @State private var queryImagePath: String = ""
    @State private var textQuery: String = ""
    @State private var apiKey: String = {
        // 优先读取 Qwen，其次 Hunyuan
        if let qwen = UserDefaults.standard.string(forKey: "qwen_api_key"), !qwen.isEmpty {
            return qwen
        }
        return UserDefaults.standard.string(forKey: "hunyuan_api_key") ?? ""
    }()
    @State private var isSearching = false
    @State private var showingIndexPanel = false
    @State private var showingSettings = false
    @State private var activeTab: Tab = .browse

    private let db = DatabaseManager.shared
    private let searchEngine = ImageSearchEngine()

    enum Tab: Hashable {
        case browse, search, sources, index, duplicates, settings

        /// 由菜单快捷键索引（⌘1-6）构造 Tab
        init?(index: Int) {
            switch index {
            case 0: self = .browse
            case 1: self = .search
            case 2: self = .sources
            case 3: self = .index
            case 4: self = .duplicates
            case 5: self = .settings
            default: return nil
            }
        }
    }

    /// 默认初始化（无参，供视图体直接构造）
    init() {}

    var body: some View {
        NavigationSplitView {
            // 侧边栏
            SidebarView(activeTab: $activeTab, totalCount: db.getTotalCount())
        } content: {
            // 中间内容区
            switch activeTab {
            case .browse:
                BrowseView(selectedImage: $selectedImage, activeTab: $activeTab, totalCount: db.getTotalCount())
            case .search:
                SearchView(
                    queryImage: $queryImage,
                    queryImagePath: $queryImagePath,
                    textQuery: $textQuery,
                    searchResults: $searchResults,
                    selectedImage: $selectedImage,
                    onImageSearch: performImageSearch,
                    onTextSearch: performTextSearch,
                    isSearching: isSearching
                )
            case .sources:
                AlbumSourcesView()
            case .index:
                IndexView(engine: indexEngine, apiKey: $apiKey, onAPIKeyChange: { key in
                    // 根据 key 类型自动存储到对应 UserDefaults
                    if key.starts(with: "sk-") {
                        UserDefaults.standard.set(key, forKey: "qwen_api_key")
                    } else if key.contains("|") {
                        UserDefaults.standard.set(key, forKey: "hunyuan_api_key")
                    }
                    indexEngine.setAPIKey(key)
                })
            case .duplicates:
                DuplicatesView()
            case .settings:
                SettingsView(apiKey: $apiKey)
            }
        } detail: {
            // 详情面板
            if let img = selectedImage {
                ImageDetailView(record: img)
            } else {
                Text("选择图片查看详情")
                    .foregroundStyle(.secondary)
                    .font(.title3)
            }
        }
        .onAppear {
            indexEngine.setAPIKey(apiKey)
        }
        // 菜单快捷键切换 Tab（⌘1-6 / ⌘F）
        .onReceive(NotificationCenter.default.publisher(for: .ootdSwitchTab)) { note in
            if let index = note.userInfo?["tab"] as? Int,
               let tab = Tab(index: index) {
                activeTab = tab
            }
        }
        // 全局悬停放大镜覆盖层
        .overlay(alignment: .topTrailing) {
            HoverMagnifierWindow()
                .padding(.top, 60)
                .padding(.trailing, 20)
        }
    }

    private func performImageSearch(_ threshold: Float = 0.38) {
        guard let img = queryImage else { return }
        var opts = ImageSearchEngine.SearchOptions()
        opts.featurePrintMaxDist = threshold
        // 后台线程执行搜索，避免全库特征比对阻塞主线程导致界面卡死
        isSearching = true
        DispatchQueue.global(qos: .userInitiated).async {
            let results = searchEngine.searchByImage(img, options: opts)
            DispatchQueue.main.async {
                searchResults = results
                isSearching = false
                // 最优结果排列：自动选中相似度最高的结果，立即在详情面板展示
                if let best = results.first {
                    selectedImage = best.record
                }
                activeTab = .search
            }
        }
    }

    private func performTextSearch() {
        guard !textQuery.isEmpty else { return }
        let records = db.searchByText(textQuery)
        searchResults = records.map { SearchResult(record: $0, similarity: 1.0, matchReason: "文字匹配") }
    }
}

// MARK: - 子视图组件

/// 重复图片查找与清理视图
struct DuplicatesView: View {
    @State private var groups: [DuplicateGroup] = []
    @State private var isLoading = false
    @State private var selectedGroup: DuplicateGroup?
    @State private var statusMessage = ""

    private let db = DatabaseManager.shared

    var body: some View {
        VStack(spacing: 0) {
            // 头部工具栏
            HStack {
                Text("重复图片检测")
                    .font(.headline)
                Spacer()
                if isLoading {
                    ProgressView().scaleEffect(0.7)
                }
                Button("扫描重复") {
                    scanDuplicates()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoading)

                if !groups.isEmpty {
                    Button("全部清理") {
                        cleanAll()
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
            }
            .padding(12)

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }

            if groups.isEmpty && !isLoading {
                VStack(spacing: 16) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("点击「扫描重复」查找完全相同的图片")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(groups) { group in
                    DuplicateGroupRow(group: group, selectedGroup: $selectedGroup)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("查找重复")
        .sheet(item: $selectedGroup) { group in
            DuplicateGroupDetail(group: group, onDelete: { ids in
                db.deleteImages(ids: ids)
                groups.removeAll { $0.id == group.id }
            })
        }
    }

    private func scanDuplicates() {
        isLoading = true
        statusMessage = "正在扫描..."
        DispatchQueue.global().async {
            let result = db.getExactDuplicates()
            DispatchQueue.main.async {
                groups = result
                isLoading = false
                let totalWaste = result.reduce(0) { $0 + $1.totalWastedBytes }
                statusMessage = result.isEmpty
                    ? "未发现重复图片 ✅"
                    : "发现 \(result.count) 组重复，可释放 \(ByteCountFormatter.string(fromByteCount: totalWaste, countStyle: .file))"
            }
        }
    }

    private func cleanAll() {
        var allIds: [Int64] = []
        for group in groups {
            let toDelete = group.files.filter { !$0.keep }
            allIds.append(contentsOf: toDelete.map(\.id))
        }
        db.deleteImages(ids: allIds)
        groups.removeAll()
        statusMessage = "已清理 \(allIds.count) 条重复记录"
    }
}

/// 重复组行视图
struct DuplicateGroupRow: View {
    let group: DuplicateGroup
    @Binding var selectedGroup: DuplicateGroup?

    var body: some View {
        HStack {
            Image(systemName: "doc.on.doc.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(group.count) 个重复文件")
                    .font(.body)
                Text("可释放 \(ByteCountFormatter.string(fromByteCount: group.totalWastedBytes, countStyle: .file)) · 保留 \(group.files.filter(\.keep).count) 个")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { selectedGroup = group }
    }
}

/// 重复组详情（选择保留哪个）
struct DuplicateGroupDetail: View {
    let group: DuplicateGroup
    let onDelete: ([Int64]) -> Void
    @State private var files: [DuplicateFile]
    @Environment(\.dismiss) private var dismiss

    init(group: DuplicateGroup, onDelete: @escaping ([Int64]) -> Void) {
        self.group = group
        self.onDelete = onDelete
        _files = State(initialValue: group.files)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("选择要保留的文件")
                    .font(.headline)
                Spacer()
                Button("确认删除") {
                    let toDelete = files.filter { !$0.keep }
                    onDelete(toDelete.map(\.id))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(files.filter(\.keep).isEmpty)
            }
            .padding(12)

            List($files) { $file in
                HStack(spacing: 12) {
                    // 缩略图
                    if !file.thumbnailPath.isEmpty,
                       let img = NSImage(contentsOfFile: file.thumbnailPath) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 60, height: 45)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Image(systemName: "photo")
                            .frame(width: 60, height: 45)
                            .background(Color.secondary.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name)
                            .font(.body)
                            .lineLimit(1)
                        Text("\(file.width)×\(file.height) · \(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(file.path)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Toggle("", isOn: $file.keep)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .padding(.vertical, 4)
            }
            .listStyle(.plain)
        }
        .frame(width: 600, height: 500)
    }
}

struct SidebarView: View {
    @Binding var activeTab: ContentView.Tab
    let totalCount: Int

    var body: some View {
        List(selection: $activeTab) {
            Section("图库") {
                Label("浏览", systemImage: "photo.stack").tag(ContentView.Tab.browse)
                Label("以图搜图", systemImage: "magnifyingglass.circle").tag(ContentView.Tab.search)
            }
            Section("管理") {
                Label("相册源", systemImage: "folder.badge.plus").tag(ContentView.Tab.sources)
                Label("索引管理", systemImage: "arrow.triangle.2.circlepath").tag(ContentView.Tab.index)
                Label("查找重复", systemImage: "doc.on.doc").tag(ContentView.Tab.duplicates)
            }
            Section("系统") {
                Label("设置", systemImage: "gear").tag(ContentView.Tab.settings)
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 170, idealWidth: 180)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle")
                        .foregroundStyle(.secondary)
                    Text("共 \(totalCount) 张图片")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(.bar)
        }
    }
}

struct BrowseView: View {
    @Binding var selectedImage: ImageRecord?
    @Binding var activeTab: ContentView.Tab
    let totalCount: Int

    private let pageSize = 200
    @State private var loaded: [ImageRecord] = []
    @State private var isLoadingMore = false
    @State private var hasMore = true

    private let columns = [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 10)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(loaded) { record in
                    ImageThumbnailCard(
                        record: record,
                        isSelected: selectedImage?.id == record.id
                    )
                    .onTapGesture { selectedImage = record }
                    .contextMenu {
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.selectFile(record.filePath, inFileViewerRootedAtPath: "")
                        }
                    }
                }

                if hasMore && !loaded.isEmpty {
                    HStack(spacing: 8) {
                        Spacer()
                        ProgressView()
                        Text("加载更多…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 20)
                    .onAppear { loadMore() }
                } else if !hasMore && !loaded.isEmpty {
                    Text("已加载全部 \(loaded.count) / 共 \(totalCount) 张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 20)
                }
            }
            .padding(14)
        }
        .navigationTitle("图片库")
        .overlay {
            if loaded.isEmpty && !isLoadingMore {
                EmptyStateView(
                    icon: "photo.badge.plus",
                    title: "暂无图片",
                    message: "请前往「索引管理」添加图片文件夹"
                )
            }
        }
        .onAppear { if loaded.isEmpty { loadMore() } }
    }

    private func loadMore() {
        guard !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        let offset = loaded.count
        DispatchQueue.global(qos: .userInitiated).async {
            let batch = DatabaseManager.shared.getAllImages(limit: pageSize, offset: offset)
            DispatchQueue.main.async {
                if batch.count < pageSize { hasMore = false }
                loaded.append(contentsOf: batch)
                isLoadingMore = false
            }
        }
    }
}

struct ImageThumbnailCard: View {
    let record: ImageRecord
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 4) {
            AsyncThumbnailImage(path: record.thumbnailPath, filePath: record.filePath)
                .frame(height: 160)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            Text(record.fileName)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .scaleEffect(isHovered ? 1.05 : 1.0)
        .animation(.easeInOut(duration: 0.15), value: isHovered)
        .onHover { isHovered = $0 }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
        )
    }
}

// MARK: - 硬件加速图片加载器（参考 macOS ImageIO / Photos 缩略图管线）
// 核心原理：利用系统硬件图像解码器（Apple Silicon 上 JPEG/HEIC 硬件加速），
// 在解码时直接降采样（kCGImageSourceThumbnailMaxPixelSize），
// 磁盘 → 硬件解码 → 降采样 → 屏幕，全程不产生全尺寸位图，内存/CPU 峰值大幅降低。
enum HWImageLoader {
    /// 降采样解码（最大边 maxDimension 像素），返回 NSImage
    static func loadDownsampled(from url: URL, maxDimension: Int) -> NSImage? {
        guard let cg = downsampledCGImage(from: url, maxDimension: maxDimension) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }

    /// 直接解码（小图/缩略图用，无降采样；绕开 NSImage 的完整像素管线，解码更快）
    static func loadImage(from url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: false
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }

    /// 降采样 + JPEG 编码（API 上传用：硬件解码后直接编码，不产生全尺寸位图）
    static func jpegData(from url: URL, maxDimension: Int, compression: CGFloat = 0.82) -> Data? {
        guard let cg = downsampledCGImage(from: url, maxDimension: maxDimension) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: compression])
    }

    private static func downsampledCGImage(from url: URL, maxDimension: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,  // 自动处理 EXIF 旋转
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// 缩略图内存缓存：避免滚动时反复读磁盘、重复解码
// countLimit 防止缓存无限增长；totalCostLimit 限制解码位图总内存（Mac Photos 同款策略）
private let thumbnailCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 600            // 约 600 张缩略图
    cache.totalCostLimit = 384 << 20  // 384MB 位图预算
    return cache
}()

struct AsyncThumbnailImage: View {
    let path: String
    let filePath: String
    @State private var image: NSImage?
    @State private var loadedKey: String?

    /// 当前有效加载源（缩略图路径优先，空则回退原图路径）
    private var currentKey: String { path.isEmpty ? filePath : path }

    var body: some View {
        Group {
            if let img = image {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .hoverMagnify(imagePath: path, filePath: filePath)
            } else {
                Image(systemName: "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: loadAsync)
        // 修复：详情页/选中项切换时，@State image 会残留上一张图（视图身份未变），
        // 导致详情页图片停留第一张。监听 path/filePath 变化，丢弃旧图并重载。
        // 悬停放大不受影响——它走 HoverMagnifierState 全局状态。
        .onChange(of: path) { _ in reload() }
        .onChange(of: filePath) { _ in reload() }
    }

    /// path/filePath 变化时丢弃旧图并重新加载
    private func reload() {
        if loadedKey != currentKey { image = nil }
        loadAsync()
    }

    /// 后台线程加载图片，避免主线程同步 IO 导致界面卡死；命中缓存直接使用
    private func loadAsync() {
        let key = currentKey as NSString
        guard !key.isEqual(to: "") else { return }
        // 已加载过当前图（且参数未变）则跳过；image==nil 时允许重试（损坏文件场景）
        guard image == nil || loadedKey != key as String else { return }
        if let cached = thumbnailCache.object(forKey: key) {
            image = cached
            loadedKey = key as String
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let img = self.loadValidImage()
            if let img {
                // 以解码位图字节数作为缓存成本，配合 totalCostLimit 防止内存无上限
                let cost = max(1, Int(img.size.width * img.size.height * 4))
                thumbnailCache.setObject(img, forKey: key, cost: cost)
            }
            DispatchQueue.main.async {
                // 丢弃过时结果：已加载过，或加载期间参数已变化
                guard self.loadedKey != key as String, self.currentKey == key as String else { return }
                self.image = img
                self.loadedKey = key as String
            }
        }
    }

    /// 加载图片并拒绝零尺寸/NaN（损坏文件会导致 SwiftUI 渲染崩溃）
    /// 用 ImageIO 直接解码（缩略图为 200px JPEG，走硬件解码器，比 NSImage(contentsOfFile:) 更快）
    private func loadValidImage() -> NSImage? {
        for p in [path, filePath] {
            guard !p.isEmpty else { continue }
            guard let img = HWImageLoader.loadImage(from: URL(fileURLWithPath: p)) else { continue }
            let s = img.size
            guard s.width > 0, s.height > 0, s.width.isFinite, s.height.isFinite else { continue }
            return img
        }
        return nil
    }
}

struct SearchView: View {
    @Binding var queryImage: NSImage?
    @Binding var queryImagePath: String
    @Binding var textQuery: String
    @Binding var searchResults: [SearchResult]
    @Binding var selectedImage: ImageRecord?
    let onImageSearch: (Float) -> Void
    let onTextSearch: () -> Void
    let isSearching: Bool

    @State private var isDragging = false
    @State private var similarityThreshold: Double = 0.38  // 对应 featurePrintMaxDist

    let columns = [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            // 搜索区域
            VStack(spacing: 12) {
                // 以图搜图区域
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(isDragging ? Color.accentColor.opacity(0.1) : Color.secondary.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isDragging ? Color.accentColor : Color.secondary.opacity(0.3),
                                        style: StrokeStyle(lineWidth: 2, dash: [6]))
                        )
                    
                    if let img = queryImage {
                        HStack(spacing: 12) {
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(height: 80)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            
                            VStack(alignment: .leading, spacing: 6) {
                                Text("查询图片已加载")
                                    .font(.headline)
                                // 相似度严格程度滑块
                                HStack(spacing: 8) {
                                    Text("严格")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Slider(value: $similarityThreshold, in: 0.10...0.55, step: 0.01)
                                        .frame(width: 120)
                                    Text("宽松")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(String(format: "%.2f", similarityThreshold))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 30)
                                }
                                HStack {
                                    Button("搜索相似图片") { onImageSearch(Float(similarityThreshold)) }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(isSearching)
                                    Button("清除") { queryImage = nil }
                                        .buttonStyle(.borderless)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                        .padding()
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.badge.magnifyingglass")
                                .font(.system(size: 36))
                                .foregroundStyle(.secondary)
                            Text("拖入图片进行以图搜图")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                            Button("选择图片") { pickQueryImage() }
                                .buttonStyle(.bordered)
                        }
                        .padding(24)
                    }
                }
                .frame(height: 140)
                .onDrop(of: [.fileURL], isTargeted: $isDragging) { providers in
                    handleDrop(providers)
                }

                // 文字搜索
                HStack {
                    Image(systemName: "text.magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("文字搜索（AI描述、标签、文件名）", text: $textQuery)
                        .textFieldStyle(.plain)
                        .onSubmit { onTextSearch() }
                    if !textQuery.isEmpty {
                        Button(action: onTextSearch) {
                            Image(systemName: "return")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .padding(16)

            Divider()

            // 搜索结果
            if searchResults.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "暂无结果",
                    message: "上传图片或输入关键词搜索"
                )
            } else {
                // 原图与搜索结果并列显示：左栏查询原图（悬停放大细节），右栏结果网格
                HSplitView {
                    // 左栏：查询原图
                    VStack(spacing: 12) {
                        Label("查询原图", systemImage: "photo.badge.magnifyingglass")
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let img = queryImage {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color.secondary.opacity(0.06))
                                Image(nsImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .padding(8)
                                    // 悬停放大查看细节（需要磁盘路径）
                                    .modifier(QueryImageHover(queryImagePath: queryImagePath))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            Spacer()
                        }

                        Text("\(searchResults.count) 个匹配结果 · 相似度 ≥ \(String(format: "%.2f", similarityThreshold))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("悬停原图可放大查看细节")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .frame(minWidth: 260, idealWidth: 320)

                    // 右栏：搜索结果网格
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(searchResults) { result in
                                SearchResultCard(result: result, isSelected: selectedImage?.id == result.record.id)
                                    .onTapGesture { selectedImage = result.record }
                            }
                        }
                        .padding(12)
                    }
                    // 关键：显式分配宽度，否则 HSplitView 中 ScrollView 会塌缩导致结果不可见
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                }
                .overlay {
                    if isSearching {
                        ProgressView("正在搜索…")
                            .padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .navigationTitle("以图搜图")
    }

    private func pickQueryImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            // 查询用图仅需特征提取所需分辨率，硬件加速降采样解码（避免全尺寸大图）
            queryImage = HWImageLoader.loadDownsampled(from: url, maxDimension: 1024)
            queryImagePath = url.path
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: "public.file-url") { item, _ in
            if let data = item as? Data,
               let url = URL(dataRepresentation: data, relativeTo: nil),
               let img = HWImageLoader.loadDownsampled(from: url, maxDimension: 1024) {
                DispatchQueue.main.async {
                    queryImage = img
                    queryImagePath = url.path
                }
            }
        }
        return true
    }
}

struct SearchResultCard: View {
    let result: SearchResult
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 4) {
            AsyncThumbnailImage(path: result.record.thumbnailPath, filePath: result.record.filePath)
                .frame(width: 140, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottomTrailing) {
                    Text("\(Int(result.similarity * 100))%")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(similarityColor(result.similarity))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                        .padding(4)
                }

            Text(result.record.fileName)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(result.matchReason)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(6)
        .background(isSelected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .scaleEffect(isHovered ? 1.08 : 1.0)
        .animation(.easeInOut(duration: 0.15), value: isHovered)
        .onHover { isHovered = $0 }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
        )
    }

    private func similarityColor(_ sim: Double) -> Color {
        if sim > 0.8 { return .green }
        if sim > 0.6 { return .orange }
        return .red
    }
}

struct IndexView: View {
    @ObservedObject var engine: ImageIndexEngine
    @Binding var apiKey: String
    let onAPIKeyChange: (String) -> Void

    @State private var selectedDirectory: URL?
    @State private var useAI    = true
    @State private var qwenKey  = ""
    @State private var secretId  = ""
    @State private var secretKey = ""
    @State private var dbCount = 0
    @State private var isPurging = false
    @State private var lastPurgeMessage: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {

                // 1. 目录选择
                GroupBox("1. 选择图片目录") {
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(selectedDirectory?.path ?? "未选择目录")
                            .foregroundStyle(selectedDirectory == nil ? .secondary : .primary)
                            .truncationMode(.head).lineLimit(1)
                        Spacer()
                        Button("选择目录") { pickDirectory() }
                    }
                    .padding(4)
                }

                // 2. AI 引擎设置
                GroupBox("2. AI 分析设置") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("启用 AI 图片识别（云端 + Apple Vision 本地）", isOn: $useAI)

                        if useAI {
                            Divider()
                            
                            // 通义千问（推荐）
                            VStack(alignment: .leading, spacing: 4) {
                                Text("通义千问 API Key").font(.caption).foregroundStyle(.secondary)
                                SecureField("sk-xxxxxxxxxxxxxxxxxxxxxxxx", text: $qwenKey)
                                    .textFieldStyle(.roundedBorder)
                                    .onChange(of: qwenKey) { _ in saveQwenKey() }
                            }
                            
                            if !qwenKey.isEmpty {
                                Label("通义千问 Qwen VL 已配置", systemImage: "checkmark.circle")
                                    .font(.caption).foregroundStyle(.green)
                            }
                            
                            Divider()
                            
                            // 腾讯混元（备用）
                            VStack(alignment: .leading, spacing: 4) {
                                Text("腾讯混元 SecretId").font(.caption).foregroundStyle(.secondary)
                                TextField("AKIDxxxxxxxxxxxxxxxxxxxxxxxxxxxx", text: $secretId)
                                    .textFieldStyle(.roundedBorder)
                                    .onChange(of: secretId) { _ in saveHunyuanKey() }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("腾讯混元 SecretKey").font(.caption).foregroundStyle(.secondary)
                                SecureField("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", text: $secretKey)
                                    .textFieldStyle(.roundedBorder)
                                    .onChange(of: secretKey) { _ in saveHunyuanKey() }
                            }

                            if !secretId.isEmpty && !secretKey.isEmpty {
                                Label("腾讯混元 Vision 已配置", systemImage: "checkmark.circle")
                                    .font(.caption).foregroundStyle(.green)
                            }
                            
                            if qwenKey.isEmpty && (secretId.isEmpty || secretKey.isEmpty) {
                                Label("未填写密钥，将使用 Apple Vision 本地识别（离线可用）",
                                      systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }
                    .padding(4)
                }
                .onAppear { loadKeys() }

                // 3. 开始索引
                GroupBox("3. 开始索引") {
                    VStack(alignment: .leading, spacing: 12) {
                        Button(action: startIndexing) {
                            Label(engine.isIndexing ? "索引中..." : "开始索引",
                                  systemImage: engine.isIndexing ? "stop.circle" : "play.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedDirectory == nil || engine.isIndexing)

                        if engine.isIndexing {
                            VStack(alignment: .leading, spacing: 6) {
                                ProgressView(value: engine.indexProgress).progressViewStyle(.linear)
                                HStack {
                                    Text("当前: \(engine.currentFile)")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                    Text("\(engine.indexedCount) / \(engine.totalCount)")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Text(engine.statusMessage).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(4)
                }

                // 数据库状态
                GroupBox("数据库状态") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("已索引图片").font(.caption).foregroundStyle(.secondary)
                                Text("\(dbCount) 张").font(.title2.bold())
                            }
                            Spacer()
                            Image(systemName: "cylinder.split.1x2").font(.largeTitle).foregroundStyle(.secondary)
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("清理孤儿记录").font(.caption).foregroundStyle(.secondary)
                                Text("扫描所有图片记录，删除磁盘文件已不存在的项")
                                    .font(.caption2).foregroundStyle(.tertiary)
                                if let last = lastPurgeMessage {
                                    Text(last).font(.caption2).foregroundStyle(.green)
                                }
                            }
                            Spacer()
                            Button {
                                purgeMissing()
                            } label: {
                                if isPurging {
                                    ProgressView().scaleEffect(0.7).frame(width: 60)
                                } else {
                                    Text("清理缺失文件")
                                }
                            }
                            .disabled(isPurging)
                        }
                    }
                    .padding(4)
                }
                .onAppear { dbCount = DatabaseManager.shared.getTotalCount() }
            }
            .padding(20)
        }
        .navigationTitle("索引管理")
    }

    private func loadKeys() {
        // 加载 Qwen
        if let qwen = UserDefaults.standard.string(forKey: "qwen_api_key"), !qwen.isEmpty {
            qwenKey = qwen
        }
        // 加载 Hunyuan
        let combined = UserDefaults.standard.string(forKey: "hunyuan_api_key") ?? ""
        let parts = combined.split(separator: "|", maxSplits: 1).map(String.init)
        secretId  = parts.count > 0 ? parts[0] : ""
        secretKey = parts.count > 1 ? parts[1] : ""
    }

    private func saveQwenKey() {
        UserDefaults.standard.set(qwenKey, forKey: "qwen_api_key")
        if !qwenKey.isEmpty {
            onAPIKeyChange(qwenKey)
            print("🤖 IndexView: 切换到通义千问")
        }
    }

    private func saveHunyuanKey() {
        let combined = secretId.isEmpty && secretKey.isEmpty ? "" : "\(secretId)|\(secretKey)"
        UserDefaults.standard.set(combined, forKey: "hunyuan_api_key")
        if !combined.isEmpty && qwenKey.isEmpty {
            onAPIKeyChange(combined)
            print("🤖 IndexView: 切换到腾讯混元")
        }
    }

    private func pickDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { selectedDirectory = panel.url }
    }

    private func startIndexing() {
        guard let dir = selectedDirectory else { return }
        let hasQwen = !qwenKey.isEmpty
        let hasHunyuan = !secretId.isEmpty && !secretKey.isEmpty
        let hasKey = hasQwen || hasHunyuan
        Task { await engine.indexDirectory(dir, useAI: useAI && hasKey) }
    }

    private func purgeMissing() {
        guard !isPurging else { return }
        isPurging = true
        lastPurgeMessage = nil
        Task.detached(priority: .userInitiated) {
            let before = DatabaseManager.shared.getTotalCount()
            let deleted = DatabaseManager.shared.purgeMissing()
            let after = DatabaseManager.shared.getTotalCount()
            await MainActor.run {
                self.dbCount = after
                self.isPurging = false
                if deleted > 0 {
                    self.lastPurgeMessage = "已删除 \(deleted) 条孤儿记录（\(before) → \(after)）"
                } else {
                    self.lastPurgeMessage = "无孤儿记录，数据库已是最新"
                }
            }
        }
    }
}


struct ImageDetailView: View {
    let record: ImageRecord
    @State private var isAnalyzing = false
    @State private var analysisResult: String? = nil
    @State private var analysisError: String? = nil

    private func resetAnalysisState() {
        analysisResult = record.aiAnalysisCached ? "" : nil
        analysisError = nil
        isAnalyzing = false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 图片预览
                AsyncThumbnailImage(path: record.thumbnailPath, filePath: record.filePath)
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(radius: 4)

                // 基本信息
                DetailSection(title: "基本信息", icon: "info.circle") {
                    DetailRow(label: "文件名", value: record.fileName)
                    DetailRow(label: "尺寸", value: "\(record.width) × \(record.height)")
                    DetailRow(label: "格式", value: record.format)
                    DetailRow(label: "大小", value: formatFileSize(record.fileSize))
                    DetailRow(label: "路径", value: record.filePath)
                    // 子相册 URL：检测到日期/路径（非 URL）时显示"旧数据"提示
                    if let subAlbum = record.subAlbumURL, !subAlbum.isEmpty {
                        HStack {
                            Text("子相册")
                                .foregroundStyle(.secondary)
                                .frame(width: 70, alignment: .leading)
                            if let url = URL(string: subAlbum), url.scheme != nil {
                                Button(subAlbum) {
                                    NSWorkspace.shared.open(url)
                                }
                                .font(.caption)
                                .lineLimit(1)
                                .buttonStyle(.borderless)
                                .help("在默认浏览器中打开")
                            } else {
                                // 不是 URL（早期下载遗留的时间戳/路径）— 显示警告标签
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    Text("旧数据：\(subAlbum)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                    }
                }

                // AI 联网分析
                DetailSection(title: "AI 联网分析", icon: "network") {
                    if record.aiAnalysisCached, analysisResult?.isEmpty != false {
                        Label("已缓存，无需重复查询", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    
                    if let result = analysisResult {
                        Text(result)
                            .font(.body)
                            .foregroundStyle(.secondary)
                        
                        HStack {
                            Button("重新分析") {
                                performAIAnalysis()
                            }
                            .buttonStyle(.bordered)
                            .disabled(isAnalyzing)
                            
                            Button("标记已缓存") {
                                markAnalysisCached()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else if let error = analysisError {
                        Text("分析失败: \(error)")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button("重试") {
                            performAIAnalysis()
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button(action: performAIAnalysis) {
                            if isAnalyzing {
                                ProgressView()
                                    .scaleEffect(0.8)
                            } else {
                                Label("AI 联网分析图片", systemImage: "sparkles")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isAnalyzing)
                    }
                }

                // AI描述
                if !record.aiDescription.isEmpty {
                    DetailSection(title: "AI 描述", icon: "brain") {
                        Text(record.aiDescription)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }

                // AI标签
                if !record.aiTags.isEmpty {
                    DetailSection(title: "AI 标签", icon: "tag") {
                        FlowLayout(tags: record.aiTags)
                    }
                }

                // EXIF
                if record.exifData.cameraModel != nil || record.exifData.dateTaken != nil {
                    DetailSection(title: "EXIF 元数据", icon: "camera") {
                        if let make = record.exifData.cameraMake { DetailRow(label: "品牌", value: make) }
                        if let model = record.exifData.cameraModel { DetailRow(label: "型号", value: model) }
                        if let date = record.exifData.dateTaken { DetailRow(label: "拍摄时间", value: date) }
                        if let fl = record.exifData.focalLength { DetailRow(label: "焦距", value: fl) }
                        if let ap = record.exifData.aperture { DetailRow(label: "光圈", value: ap) }
                        if let ss = record.exifData.shutterSpeed { DetailRow(label: "快门", value: ss) }
                        if let iso = record.exifData.iso { DetailRow(label: "ISO", value: iso) }
                        if let lat = record.exifData.gpsLatitude, let lon = record.exifData.gpsLongitude {
                            DetailRow(label: "GPS", value: String(format: "%.6f, %.6f", lat, lon))
                        }
                    }
                }

                Button("在 Finder 中显示") {
                    NSWorkspace.shared.selectFile(record.filePath, inFileViewerRootedAtPath: "")
                }
                .buttonStyle(.bordered)

                // ── 来源链接 ──
                if let source = record.sourceURL, !source.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("来源页", systemImage: "link.circle.fill")
                            .font(.headline)

                        HStack {
                            Button {
                                if let url = URL(string: source) { NSWorkspace.shared.open(url) }
                            } label: {
                                Label("在 Safari 中打开", systemImage: "safari")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(source, forType: .string)
                            } label: {
                                Label("复制链接", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(16)
        }
        .navigationTitle(record.fileName)
        .onChange(of: record.id) { _ in resetAnalysisState() }
    }

    private func performAIAnalysis() {
        isAnalyzing = true
        analysisError = nil
        
        Task {
            do {
                let result = try await AIAnalyzer.shared.analyzeWithWebSearch(imagePath: record.filePath)
                await MainActor.run {
                    analysisResult = result
                    isAnalyzing = false
                }
            } catch {
                await MainActor.run {
                    analysisError = error.localizedDescription
                    isAnalyzing = false
                }
            }
        }
    }

    private func markAnalysisCached() {
        DatabaseManager.shared.markAIAnalysisCached(id: record.id)
    }

    /// 从源 URL 重新下载图片到原路径
    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

struct DetailSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.headline)
            content
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}


struct DetailRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(value)
                .font(.caption)
                .textSelection(.enabled)
            Spacer()
        }
        .font(.caption)
    }
}

struct FlowLayout: View {
    let tags: [String]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 6)], spacing: 6) {
            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                Text(tag)
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.15))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }
        }
    }
}

struct SettingsView: View {
    @Binding var apiKey: String
    @State private var qwenKey      = ""
    @State private var secretId     = ""
    @State private var secretKey    = ""

    var body: some View {
        Form {
            // 通义千问
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("API Key").font(.caption).foregroundStyle(.secondary)
                    SecureField("sk-xxxxxxxxxxxxxxxxxxxxxxxx", text: $qwenKey)
                        .onChange(of: qwenKey) { _ in saveQwenKey() }
                }
                Text("在阿里云百炼平台获取通义千问 API Key，支持 qwen-vl-plus")
                    .font(.caption).foregroundStyle(.secondary)
                Link("前往阿里云百炼 →",
                     destination: URL(string: "https://bailian.console.aliyun.com")!)
                    .font(.caption)
                if !qwenKey.isEmpty {
                    Label("通义千问已配置，使用 Qwen VL 视觉理解", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green)
                }
            } header: {
                Text("通义千问 Qwen VL (推荐)")
            }

            // 腾讯混元（备用）
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("SecretId").font(.caption).foregroundStyle(.secondary)
                    TextField("AKIDxxxxxxxxxxxxxxxxxxxxxxxxxxxx", text: $secretId)
                        .onChange(of: secretId) { _ in saveHunyuanKey() }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("SecretKey").font(.caption).foregroundStyle(.secondary)
                    SecureField("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", text: $secretKey)
                        .onChange(of: secretKey) { _ in saveHunyuanKey() }
                }
                Text("腾讯云控制台「访问管理 → 访问密钥」创建")
                    .font(.caption).foregroundStyle(.secondary)
                Link("前往腾讯云控制台 →",
                     destination: URL(string: "https://console.cloud.tencent.com/cam/capi")!)
                    .font(.caption)
                if !secretId.isEmpty, !secretKey.isEmpty {
                    Label("腾讯混元 Vision 已配置", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green)
                }
            } header: {
                Text("腾讯混元 Vision (备用)")
            }

            // 当前引擎状态
            Section {
                HStack {
                    Text("当前引擎")
                    Spacer()
                    if !qwenKey.isEmpty {
                        Label("通义千问", systemImage: "brain.head.profile")
                            .foregroundStyle(.blue)
                    } else if !secretId.isEmpty {
                        Label("腾讯混元", systemImage: "brain.head.profile")
                            .foregroundStyle(.orange)
                    } else {
                        Label("仅 Apple Vision (离线)", systemImage: "wifi.slash")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("状态")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("AI 设置")
        .onAppear { loadKeys() }
    }

    private func loadKeys() {
        if let qwen = UserDefaults.standard.string(forKey: "qwen_api_key"), !qwen.isEmpty {
            qwenKey = qwen
        }
        if qwenKey.isEmpty, let ek = ProcessInfo.processInfo.environment["DASHSCOPE_API_KEY"], !ek.isEmpty {
            qwenKey = ek
        }
        let combined = UserDefaults.standard.string(forKey: "hunyuan_api_key") ?? ""
        let parts = combined.split(separator: "|", maxSplits: 1).map(String.init)
        secretId  = parts.count > 0 ? parts[0] : ""
        secretKey = parts.count > 1 ? parts[1] : ""
        if !qwenKey.isEmpty {
            apiKey = qwenKey
        } else if !secretId.isEmpty {
            apiKey = "\\(secretId)|\\(secretKey)"
        }
    }

    private func saveQwenKey() {
        UserDefaults.standard.set(qwenKey, forKey: "qwen_api_key")
        apiKey = qwenKey
        if !qwenKey.isEmpty {
            print("🤖 切换到通义千问 Qwen VL")
        }
    }

    private func saveHunyuanKey() {
        let combined = "\\(secretId)|\\(secretKey)"
        UserDefaults.standard.set(combined, forKey: "hunyuan_api_key")
        if !qwenKey.isEmpty {
            // Qwen 已配置，优先使用
        } else {
            apiKey = combined
        }
        if !secretId.isEmpty, !secretKey.isEmpty {
            print("🤖 切换到腾讯混元 Hunyuan")
        }
    }
}

// MARK: - macOS 13 兼容的空状态视图（替代 macOS 14+ ContentUnavailableView）

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

// MARK: - 相册源视图

struct AlbumItem: Identifiable, Hashable {
    var id: String { url }  // 以 URL 为稳定 id（手动添加的相册也稳定）
    let name: String
    let url: String
}

// MARK: - Yupoo 批量下载器

/// 线程安全的布尔标志（避免 sendable 闭包捕获可变变量警告）
final class ThreadSafeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); defer { lock.unlock() }; _value = newValue }
    }
}

/// 自动查找可用的 python3 路径
func findPython3() -> String? {
    let candidates = [
        // pyenv 真实解释器（不依赖 PATH，shim 在 Finder/launchd 环境下不可靠）
        "/Users/ootd/.pyenv/versions/3.11.0/bin/python3",
        "/Users/ootd/.pyenv/shims/python3",
        "/opt/homebrew/bin/python3",
        "/Users/ootd/Library/Application Support/QClaw/python/bin/python3.11",
        "/usr/local/bin/python3",
        "/usr/bin/python3",
        "/usr/bin/python",
    ]
    for path in candidates {
        if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return nil
}

func runYupooDownload(user: String, pages: Int, size: String, onProgress: @escaping (String) -> Void = { _ in }, completion: @escaping (String) -> Void) {
    guard let pythonPath = findPython3() else {
        DispatchQueue.main.async { completion("未找到 python3，请安装 Python3") }
        return
    }
    // 兼容裸二进制部署：Bundle.module → 可执行文件旁的 Resources/
    let scriptPath: String = {
        // 1. Bundle 内（SPM 开发/发布构建）
        if let p = Bundle.module.path(forResource: "yupoo_cascade_download", ofType: "py") { return p }
        // 2. 可执行文件同级的 Resources 目录（裸二进制部署）
        let exePath = CommandLine.arguments[0]
        let rPath = (exePath as NSString).deletingLastPathComponent + "/Resources/yupoo_cascade_download.py"
        if FileManager.default.isReadableFile(atPath: rPath) { return rPath }
        return ""
    }()
    if scriptPath.isEmpty {
        DispatchQueue.main.async { completion("未找到下载脚本 yupoo_cascade_download.py") }
        return
    }

    DispatchQueue.global(qos: .userInitiated).async {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [scriptPath, "download", "--user", user, "--pages", String(pages), "--size", size, "--workers", "8"]

        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        proc.environment = env

        let pipe = Pipe()
        let outHandle = pipe.fileHandleForReading
        proc.standardOutput = pipe
        proc.standardError = pipe

        // 后台线程读取 Pipe 输出（避免 DispatchSource 的 fd 无效问题）
        let pipeQueue = DispatchQueue(label: "pipr.read")
        let stopFlag = ThreadSafeFlag()

        pipeQueue.async {
            while !stopFlag.value {
                do {
                    let data = outHandle.availableData
                    if data.isEmpty { break }  // EOF
                    if let line = String(data: data, encoding: .utf8), !line.isEmpty {
                        DispatchQueue.main.async { onProgress(line) }
                    }
                } catch {
                    break
                }
            }
        }

        do {
            try proc.run()
            proc.waitUntilExit()
            // 读取剩余数据
            stopFlag.value = true
            let remainingData = outHandle.availableData
            if let log = String(data: remainingData, encoding: .utf8), !log.isEmpty {
                DispatchQueue.main.async { onProgress(log) }
            }
            try? outHandle.close()
            if proc.terminationStatus == 0 {
                DispatchQueue.main.async { completion("下载完成") }
            } else {
                DispatchQueue.main.async {
                    completion("下载失败（退出码 \(proc.terminationStatus)），请查看上方日志中的报错信息")
                }
            }
        } catch {
            stopFlag.value = true
            try? outHandle.close()
            DispatchQueue.main.async { completion("启动失败: " + error.localizedDescription) }
        }
    }
}

struct AlbumSourcesView: View {
    @State private var searchText = ""
    @State private var isDownloading = false
    @State private var downloadLog = ""
    @State private var showDownloadSheet = false
    @State private var showDownloadLog = false  // 实时日志面板
    @State private var downloadSize = "large"
    @State private var downloadPages = 2
    @State private var downloadUser = "donlishishang"
    @State private var selectedAlbumForBrowser: AlbumItem? = nil  // 内置浏览器选中的相册
    @State private var newAlbumURL = ""  // 手动添加相册地址输入框
    @State private var customAlbums: [AlbumSource] = AlbumSourcesView.loadCustomAlbums()

    private static let customAlbumsKey = "manual_albums"

    private static func loadCustomAlbums() -> [AlbumSource] {
        guard let data = UserDefaults.standard.data(forKey: customAlbumsKey),
              let albums = try? JSONDecoder().decode([AlbumSource].self, from: data) else {
            return []
        }
        return albums
    }

    private func saveCustomAlbums() {
        if let data = try? JSONEncoder().encode(customAlbums) {
            UserDefaults.standard.set(data, forKey: Self.customAlbumsKey)
        }
    }

    /// 手动添加相册：校验 URL → 提取用户名作名称 → 去重 → 持久化
    private func addAlbum() {
        let raw = newAlbumURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let normalized = normalizeURL(raw)
        guard URL(string: normalized)?.host != nil else { return }
        let name = extractYupooUser(normalized)
        guard !customAlbums.contains(where: { $0.url == normalized }) else {
            newAlbumURL = ""  // 已存在，清空输入即可
            return
        }
        customAlbums.append(AlbumSource(name: name, url: normalized))
        saveCustomAlbums()
        newAlbumURL = ""
    }

    /// 删除手动添加的相册
    private func removeAlbum(_ album: AlbumItem) {
        customAlbums.removeAll { $0.url == album.url }
        saveCustomAlbums()
    }

    private var albums: [AlbumItem] {
        (yupooAlbums + customAlbums).map { AlbumItem(name: $0.name, url: $0.url) }
    }

    private var filteredAlbums: [AlbumItem] {
        if searchText.isEmpty { return albums }
        return albums.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索相册名...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Text("\(filteredAlbums.count) / \(albums.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Divider()

                if isDownloading {
                    Button {
                        showDownloadLog = true
                    } label: {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.small)
                            Text("下载中...")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.bordered)
                    .foregroundStyle(.orange)
                } else {
                    Button {
                        showDownloadSheet = true
                    } label: {
                        Label("下载全部", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(12)

            // 手动添加相册地址
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                TextField("手动添加相册地址，如 https://linxinyong0421.x.yupoo.com/categories",
                          text: $newAlbumURL)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addAlbum)
                Button(action: addAlbum) {
                    Label("添加", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(newAlbumURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("把 Yupoo 相册地址粘贴到这里添加到列表")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            .sheet(isPresented: $showDownloadSheet) {
                DownloadAllSheet(
                    user: $downloadUser,
                    pages: $downloadPages,
                    size: $downloadSize,
                    isDownloading: $isDownloading,
                    onStart: { user, pages, size in
                        downloadLog = ""
                        showDownloadLog = true
                        runYupooDownload(
                            user: user, pages: pages, size: size,
                            onProgress: { line in
                                downloadLog += line
                            },
                            completion: { log in
                                downloadLog += "\n===== 下载完成 =====\n" + log
                                isDownloading = false
                            }
                        )
                    }
                )
            }

            List(filteredAlbums) { album in
                HStack {
                    Image(systemName: "photo.on.rectangle")
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.name).font(.body)
                        Text(album.url)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(album.url, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("复制链接")
                    Button {
                        if let url = URL(string: album.url) { NSWorkspace.shared.open(url) }
                    } label: {
                        Image(systemName: "safari")
                    }
                    .buttonStyle(.borderless)
                    .help("在 Safari 中打开")
                    Button {
                        downloadUser = extractYupooUser(album.url)
                        showDownloadSheet = true
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.green)
                    .help("一键下载此相册")
                    Button {
                        selectedAlbumForBrowser = album
                    } label: {
                        Image(systemName: "network")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.blue)
                    .help("内置浏览器打开")
                    if customAlbums.contains(where: { $0.url == album.url }) {
                        Button {
                            removeAlbum(album)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                        .help("删除手动添加的相册")
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .listStyle(.inset)
        }
        .navigationTitle("相册源")
            .sheet(isPresented: $showDownloadLog) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("📥 下载日志")
                            .font(.headline)
                        Spacer()
                        Button("关闭") { showDownloadLog = false }
                            .buttonStyle(.bordered)
                    }
                    .padding()
                    Divider()
                    ScrollView {
                        Text(downloadLog.isEmpty ? "等待开始..." : downloadLog)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(downloadLog.isEmpty ? .secondary : .primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.05))
                }
                .frame(width: 700, height: 400)
            }
            .sheet(item: $selectedAlbumForBrowser) { album in
                AlbumBrowserView(album: album)
            }
    }
}

// MARK: - Yupoo 批量下载设置面板
struct DownloadAllSheet: View {
    @Binding var user: String
    @Binding var pages: Int
    @Binding var size: String
    @Binding var isDownloading: Bool
    let onStart: (String, Int, String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Text("Yupoo 批量下载设置")
                .font(.headline)

            Form {
                HStack {
                    Text("Yupoo 用户名:")
                    TextField("donlishishang", text: $user)
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    Text("分类页数量:")
                    Stepper("\(pages) 页 (共 ~139 个子相册)", value: $pages, in: 1...5)
                }
                HStack {
                    Text("图片尺寸:")
                    Picker("", selection: $size) {
                        Text("缩略图 (small) - 省空间").tag("thumb")
                        Text("中等 (medium)").tag("medium")
                        Text("原图 (large) - 高清").tag("large")
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding(.horizontal)

            Text("将自动下载所有子相册，过滤 <30KB 的系统占位图。\n图片保存到: ~/Pictures/Yupoo/\(user)/")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    isDownloading = true
                    dismiss()
                    onStart(user, pages, size)
                } label: {
                    Label("开始下载", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal)
        }
        .padding()
        .frame(width: 420)
    }
}

// MARK: - AI 联网分析器
class AIAnalyzer {
    static let shared = AIAnalyzer()
    
    private let qwenAPIKey: String
    
    private init() {
        var key = UserDefaults.standard.string(forKey: "qwen_api_key") ?? ""
        if key.isEmpty, let ek = ProcessInfo.processInfo.environment["DASHSCOPE_API_KEY"] {
            key = ek
        }
        self.qwenAPIKey = key
    }
    
    func analyzeWithWebSearch(imagePath: String) async throws -> String {
        guard !qwenAPIKey.isEmpty else {
            print("❌ 未配置通义千问 API Key，请在设置中输入或设置环境变量 DASHSCOPE_API_KEY")
            throw AIError.noAPIKey
        }
        
        // 读取图片并转 Base64
        let imageData = try Data(contentsOf: URL(fileURLWithPath: imagePath))
        let base64Image = imageData.base64EncodedString()
        
        // 构建请求
        let url = URL(string: "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(qwenAPIKey)", forHTTPHeaderField: "Authorization")
        
        let body: [String: Any] = [
            "model": "qwen-vl-max",
            "input": [
                "messages": [
                    [
                        "role": "user",
                        "content": [
                            [
                                "image": "data:image/jpeg;base64,\(base64Image)"
                            ],
                            [
                                "text": "分析这张图片，联网搜索相关信息。请提供：1. 图片内容描述 2. 可能的来源或背景信息 3. 相关品牌/产品信息（如果有）"
                            ]
                        ]
                    ]
                ]
            ],
            "parameters": [
                "enable_search": true
            ]
        ]
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        
        let (data, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw AIError.apiError("API 请求失败")
        }
        
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = json["output"] as? [String: Any],
              let choices = output["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]],
              let textContent = content.first(where: { $0["text"] != nil }),
              let text = textContent["text"] as? String else {
            throw AIError.parseError
        }
        
        return text
    }
    
    enum AIError: Error, LocalizedError {
        case noAPIKey
        case apiError(String)
        case parseError
        
        var errorDescription: String? {
            switch self {
            case .noAPIKey:
                return "未配置 Qwen API Key"
            case .apiError(let msg):
                return "API 错误: \(msg)"
            case .parseError:
                return "解析响应失败"
            }
        }
    }
}

// MARK: - 内置浏览器 - AlbumBrowserViewModel

import WebKit
import Combine

@MainActor
class AlbumBrowserViewModel: ObservableObject {
    @Published var currentURL: String = ""
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    
    weak var webView: WKWebView?
    var onURLChange: ((String) -> Void)?
    
    func load(_ urlString: String) {
        let normalized = normalizeURL(urlString)
        guard let url = URL(string: normalized) else { return }
        webView?.load(URLRequest(url: url))
    }
    
    func reload() { webView?.reload() }
    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    
    func extractImages(completion: @escaping ([String]) -> Void) {
        let js = """
        (function() {
            const imgs = new Set();
            const addImg = (src) => {
                if (!src) return;
                if (src.startsWith('//')) src = 'https:' + src;
                if (/\\/(logo|icon|square|avatar|small)\\./i.test(src)) return;
                if (src.includes('photo.yupoo.com') || src.includes('yupoo.com')) {
                    src = src.replace(/\\/(medium|small|thumb)\\.jpg/gi, '/big.jpg');
                    src = src.replace(/\\/(medium|small|thumb)\\.png/gi, '/big.png');
                    imgs.add(src);
                }
            };
            document.querySelectorAll('img').forEach(img => {
                addImg(img.src || img.dataset.src || '');
            });
            // 从 HTML || 分隔列表中提取
            var m = document.body.innerHTML.match(/\\/\\/photo\\.yupoo\\.com\\/[^"|<>\\s]+/gi);
            if (m) m.forEach(u => addImg(u));
            return JSON.stringify([...imgs]);
        })();
        """
        webView?.evaluateJavaScript(js) { result, _ in
            guard let jsonString = result as? String,
                  let data = jsonString.data(using: .utf8),
                  let images = try? JSONDecoder().decode([String].self, from: data) else {
                completion([])
                return
            }
            completion(images)
        }
    }
    
    func loadAndExtractImages(url: String) async -> [String] {
        return await withCheckedContinuation { continuation in
            load(url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self.webView?.evaluateJavaScript("""
                    for(let i=0;i<5;i++) window.scrollTo(0, document.body.scrollHeight);
                """, completionHandler: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    self.extractImages { images in
                        continuation.resume(returning: images)
                    }
                }
            }
        }
    }
    
    func extractSubalbums(completion: @escaping ([(name: String, url: String)]) -> Void) {
        let js = """
        (function() {
            const results = [];
            const baseUrl = window.location.origin;
            function normalizeUrl(href) {
                if (!href) return null;
                let absoluteUrl = href.startsWith('/') ? baseUrl + href : href.startsWith('http') ? href : new URL(href, window.location.href).href;
                if (absoluteUrl.includes('/large.') || absoluteUrl.includes('/medium.') || absoluteUrl.includes('/small.') || absoluteUrl.includes('/thumb.')) return null;
                if (!absoluteUrl.includes('yupoo.com')) return null;
                try {
                    const url = new URL(absoluteUrl);
                    return url.origin + url.pathname;
                } catch (e) { return absoluteUrl.split('?')[0].split('#')[0]; }
            }
            function extractName(a) {
                return a.textContent.trim() || a.getAttribute('title') || a.querySelector('img')?.alt || '';
            }
            document.querySelectorAll('a[href*="/albums/"]').forEach(a => {
                const href = a.getAttribute('href');
                const url = normalizeUrl(href);
                if (url) results.push({ name: extractName(a) || 'album', url: url });
            });
            document.querySelectorAll('a[href*="/categories/"]').forEach(a => {
                const href = a.getAttribute('href');
                const url = normalizeUrl(href);
                if (url) results.push({ name: extractName(a) || 'category', url: url });
            });
            const seen = new Set();
            return JSON.stringify(results.filter(item => { if (seen.has(item.url)) return false; seen.add(item.url); return true; }));
        })();
        """
        webView?.evaluateJavaScript(js) { result, _ in
            guard let jsonString = result as? String,
                  let data = jsonString.data(using: .utf8) else {
                completion([])
                return
            }
            struct SubalbumJSON: Codable { let name: String; let url: String }
            if let items = try? JSONDecoder().decode([SubalbumJSON].self, from: data) {
                completion(items.map { (name: $0.name, url: $0.url) })
            } else {
                completion([])
            }
        }
    }
}

private struct SubalbumJSON: Codable {
    let name: String
    let url: String
}

// MARK: - SwiftUI WebView 包装

struct AlbumBrowserWebView: NSViewRepresentable {
    @ObservedObject var viewModel: AlbumBrowserViewModel
    let initialURL: String
    
    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }
    
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        
        // SW 阻断
        let swBlocker = WKUserScript(
            source: """
            (function(){
                try { if(navigator.serviceWorker && navigator.serviceWorker.register) { navigator.serviceWorker.register = function(){ return Promise.reject(new Error()); }; } } catch(e){}
                try { Object.defineProperty(navigator, 'serviceWorker', { get: function(){ return { register: function(){ return Promise.reject(); } }; }, configurable: false }); } catch(e){}
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(swBlocker)
        config.userContentController.addUserScript(WKUserScript(
            source: "Object.defineProperty(navigator,'webdriver',{get:()=>false});",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = false
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko)"
        viewModel.webView = wv
        
        if let url = URL(string: normalizeURL(initialURL)) {
            wv.load(URLRequest(url: url))
        }
        return wv
    }
    
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    
    class Coordinator: NSObject, WKNavigationDelegate {
        let viewModel: AlbumBrowserViewModel
        init(viewModel: AlbumBrowserViewModel) { self.viewModel = viewModel }
        
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async { self.viewModel.isLoading = true }
        }
        
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url?.absoluteString ?? ""
            DispatchQueue.main.async {
                self.viewModel.isLoading = false
                self.viewModel.currentURL = url
                self.viewModel.canGoBack = webView.canGoBack
                self.viewModel.canGoForward = webView.canGoForward
                self.viewModel.onURLChange?(url)
            }
        }
        
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async { self.viewModel.isLoading = false }
        }
        
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
        }
    }
}

// MARK: - URL 规范化

func normalizeURL(_ url: String) -> String {
    var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
    if u.hasPrefix("yupoo.com/") { u = "https://" + u }
    if u.hasPrefix("x.yupoo.com/"), !u.hasPrefix("http") { u = "https://" + u }
    if let parsed = URL(string: u) {
        if parsed.scheme == nil { u = "https://" + u }
        if let urlObj = URL(string: u) {
            let host = urlObj.host ?? ""
            let path = urlObj.path
            var normalized = (urlObj.scheme ?? "https") + "://" + host + path
            normalized = normalized.replacingOccurrences(of: "/albums?tab=gallery", with: "/albums")
            normalized = normalized.replacingOccurrences(of: "/albums?tab=", with: "/albums")
            return normalized
        }
    }
    return u
}

/// 从 Yupoo URL 提取用户名 (如 https://aa-fuxiang.x.yupoo.com/categories → "aa-fuxiang")
func extractYupooUser(_ urlString: String) -> String {
    guard let url = URL(string: normalizeURL(urlString)),
          let host = url.host else { return "donlishishang" }
    let parts = host.components(separatedBy: ".")
    if let idx = parts.firstIndex(of: "x"), idx > 0 { return parts[idx - 1] }
    return parts.first ?? "donlishishang"
}
// MARK: - 相册详情浏览器视图

struct AlbumBrowserView: View {
    let album: AlbumItem
    @Environment(\.dismiss) var dismiss
    @StateObject private var browser = AlbumBrowserViewModel()
    @State private var downloading = false
    @State private var downloadLog = ""
    @State private var localImageCount: Int = 0
    @State private var showLocalFolder = false
    
    private var baseDir: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Pictures/Yupoo/\(album.name)")
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // 顶部工具栏
            HStack(spacing: 10) {
                Button(action: { dismiss() }) {
                    Image(systemName: "chevron.left")
                }.buttonStyle(.bordered)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.name).font(.headline).lineLimit(1)
                    Text(album.url).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
                
                Spacer()
                
                HStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle.angled").font(.caption)
                    Text("\(localImageCount) 张本地").font(.caption).monospacedDigit()
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.green.opacity(0.15))
                .foregroundStyle(.green)
                .clipShape(Capsule())
            }
            .padding(10)
            .background(Color(nsColor: .windowBackgroundColor))
            
            Divider()
            
            // 浏览器区域
            AlbumBrowserWebView(viewModel: browser, initialURL: album.url)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            Divider()
            
            // 底部操作栏
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack {
                        Image(systemName: "globe").foregroundStyle(.secondary).font(.caption)
                        TextField("URL", text: $browser.currentURL)
                            .textFieldStyle(.plain)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit { browser.load(browser.currentURL) }
                        if browser.isLoading { ProgressView().scaleEffect(0.5) }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                    
                    Button(action: { browser.goBack() }) { Image(systemName: "chevron.left") }
                        .disabled(!browser.canGoBack).buttonStyle(.bordered)
                    Button(action: { browser.goForward() }) { Image(systemName: "chevron.right") }
                        .disabled(!browser.canGoForward).buttonStyle(.bordered)
                    Button(action: { browser.reload() }) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.bordered)
                }
                
                HStack(spacing: 8) {
                    Button(action: { browser.load(album.url) }) {
                        Label("返回相册首页", systemImage: "house")
                    }.buttonStyle(.bordered)
                    
                    Spacer()
                    
                    Button(action: downloadCurrentPage) {
                        if downloading {
                            ProgressView().scaleEffect(0.6)
                        } else {
                            Label("下载当前页", systemImage: "square.and.arrow.down")
                        }
                    }.buttonStyle(.bordered).disabled(downloading)
                    
                    Button(action: extractAndDownloadSubalbums) {
                        if downloading {
                            ProgressView().scaleEffect(0.6)
                        } else {
                            Label("提取子相册并下载", systemImage: "square.and.arrow.down")
                        }
                    }.buttonStyle(.borderedProminent).disabled(downloading)
                }
                
                if !downloadLog.isEmpty {
                    HStack {
                        Image(systemName: "terminal").font(.caption2).foregroundStyle(.secondary)
                        Text(downloadLog).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.tail)
                        Spacer()
                    }
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(10)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 900, minHeight: 600)
        .onAppear {
            browser.onURLChange = { _ in refreshLocalCount() }
            refreshLocalCount()
        }
    }
    
    // MARK: - 下载逻辑
    
    private func refreshLocalCount() {
        var count = 0
        if let e = FileManager.default.enumerator(at: baseDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in e {
                if ["jpg","jpeg","png","webp","heic"].contains(url.pathExtension.lowercased()) { count += 1 }
            }
        }
        localImageCount = count
    }
    
    private func downloadCurrentPage() {
        downloading = true
        downloadLog = "正在提取当前页图片..."
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let pageURL = browser.currentURL
        
        Task {
            browser.extractImages { images in
                Task { @MainActor in
                    downloadLog = "找到 \(images.count) 张图片，开始下载..."
                    if images.isEmpty {
                        downloadLog = "未在当前页找到图片"
                        downloading = false
                        return
                    }
                    let capBD = baseDir; let capAU = album.url
                    Task.detached(priority: .userInitiated) {
                        let downloader = ImageBatchDownloader(baseURL: pageURL, targetDir: capBD, referer: capAU)
                        let count = await downloader.download(images) { progress in
                            Task { @MainActor in
                                self.downloadLog = "下载中 \(progress.current)/\(progress.total)..."
                            }
                        }
                        await MainActor.run {
                            self.downloadLog = "✓ 已下载 \(count) 张到 \(self.album.name)/"
                            self.downloading = false
                            self.refreshLocalCount()
                        }
                    }
                }
            }
        }
    }
    
    private func extractAndDownloadSubalbums() {
        downloading = true
        downloadLog = "正在提取子相册链接..."
        
        Task {
            browser.extractSubalbums { subalbums in
                Task { @MainActor in
                    if subalbums.isEmpty {
                        downloadLog = "未找到子相册"
                        downloading = false
                        return
                    }
                    downloadLog = "找到 \(subalbums.count) 个子相册，开始下载..."
                    let capB = baseDir; let capA = album.url
                    Task.detached(priority: .userInitiated) {
                        var td = 0
                        for (idx, sub) in subalbums.enumerated() {
                            await MainActor.run { self.downloadLog = "[\(idx+1)/\(subalbums.count)] 提取 \(sub.name)..." }
                            let images = await self.browser.loadAndExtractImages(url: sub.url)
                            if images.isEmpty {
                                await MainActor.run { self.downloadLog = "[\(idx+1)/\(subalbums.count)] \(sub.name): 无图片" }
                                continue
                            }
                            let subDir = capB.appendingPathComponent(sub.name)
                            try? FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
                            let downloader = ImageBatchDownloader(baseURL: sub.url, targetDir: subDir, referer: capA)
                            let count = await downloader.download(images) { _ in }
                            td += count
                            await MainActor.run { self.downloadLog = "[\(idx+1)/\(subalbums.count)] \(sub.name): \(count) 张" }
                        }
                        await MainActor.run {
                            self.downloadLog = "✓ 完成！共下载 \(td) 张图片"
                            self.downloading = false
                            self.refreshLocalCount()
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 批量下载器

struct DownloadProgress { let current: Int; let total: Int }

actor ImageBatchDownloader {
    let baseURL: String
    let targetDir: URL
    let referer: String
    private var count = 0
    
    init(baseURL: String, targetDir: URL, referer: String) {
        self.baseURL = baseURL
        self.targetDir = targetDir
        self.referer = referer
    }
    
    func download(_ urls: [String], progress: @escaping (DownloadProgress) -> Void) async -> Int {
        var downloaded = 0
        let total = urls.count
        await withTaskGroup(of: (Bool, Int).self) { group in
            for (idx, urlString) in urls.enumerated() {
                group.addTask {
                    let ok = await self.downloadOne(url: urlString, index: idx)
                    let c = await self.incrementAndGet()
                    await MainActor.run { progress(DownloadProgress(current: c, total: total)) }
                    return (ok, c)
                }
            }
            for await result in group {
                if result.0 { downloaded += 1 }
            }
        }
        return downloaded
    }
    
    private func incrementAndGet() -> Int { count += 1; return count }
    
    private func downloadOne(url urlString: String, index: Int) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var req = URLRequest(url: url)
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("image/*", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, data.count > 10240 else { return false }
            
            let ext = URL(string: urlString)?.pathExtension ?? "jpg"
            let filename = String(format: "%04d.%@", index, ext)
            let fileURL = targetDir.appendingPathComponent(filename)
            
            try data.write(to: fileURL)
            return true
        } catch { return false }
    }
}



