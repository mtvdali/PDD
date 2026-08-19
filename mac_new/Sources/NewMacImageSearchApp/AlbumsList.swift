import Foundation

struct AlbumSource: Identifiable, Codable {
    var id = UUID()
    let name: String
    let url: String

    enum CodingKeys: String, CodingKey {
        case name, url
    }
}

// 从 JSON 文件加载相册源
let yupooAlbums: [AlbumSource] = {
    // 1. 尝试从 Bundle 加载
    if let url = Bundle.module.url(forResource: "yupoo_albums", withExtension: "json"),
       let data = try? Data(contentsOf: url),
       let albums = try? JSONDecoder().decode([AlbumSource].self, from: data) {
        return albums
    }
    // 2. 尝试从文件系统加载（裸二进制部署）
    let paths = [
        Bundle.main.bundlePath + "/Resources/yupoo_albums.json",
        "/Users/ootd/image_app/mac_new/Resources/yupoo_albums.json"
    ]
    for path in paths {
        if FileManager.default.fileExists(atPath: path),
           let data = FileManager.default.contents(atPath: path),
           let albums = try? JSONDecoder().decode([AlbumSource].self, from: data) {
            return albums
        }
    }
    // 3. 返回空数组作为后备
    return []
}()
