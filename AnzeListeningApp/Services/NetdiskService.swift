import Foundation
import OSLog

// MARK: - 网盘数据模型（API 返回）

struct NetdiskFile: Identifiable, Hashable {
    let id: String          // fs_id 字符串
    let name: String
    let path: String
    let isDir: Bool
    let size: Int64
    let blockDuration: Int? // 部分接口返回的时长（秒）

    var isAudio: Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp3", "m4a", "aac", "wav", "flac", "m4b"].contains(ext)
    }
}

enum NetdiskError: LocalizedError {
    case authRequired
    case api(String)
    case invalidURL
    case emptyDownloadLink

    var errorDescription: String? {
        switch self {
        case .authRequired: return "请先连接百度网盘"
        case .api(let m): return "网盘接口错误：\(m)"
        case .invalidURL: return "链接无效"
        case .emptyDownloadLink: return "没有拿到下载链接"
        }
    }
}

/// 封装百度网盘 listall / download 接口。只访问 /apps/安泽听力宝/ 目录。
@MainActor
final class NetdiskService: ObservableObject {
    @Published var isLoading = false
    @Published var errorMessage = ""
    private let auth: BaiduAuth
    private let logger = Logger(subsystem: "com.anze.listening", category: "netdisk")
    private let session = URLSession.shared
    private let audioExts = ["mp3", "m4a", "aac", "wav", "flac", "m4b"]

    init(auth: BaiduAuth) { self.auth = auth }

    /// 列目录。path 为绝对路径，必须在 rootPath 之内。
    func list(path: String = BaiduConfig.rootPath) async throws -> [NetdiskFile] {
        guard let token = try? await auth.ensureValidToken() else { throw NetdiskError.authRequired }
        var comps = URLComponents(string: "https://pan.baidu.com/rest/2.0/xpan/file")!
        comps.queryItems = [
            URLQueryItem(name: "method", value: "listall"),
            URLQueryItem(name: "access_token", value: token),
            URLQueryItem(name: "dir", value: path),
            URLQueryItem(name: "order", value: "name"),
            URLQueryItem(name: "desc", value: "0"),
            URLQueryItem(name: "start", value: "0"),
            URLQueryItem(name: "limit", value: "1000"),
            URLQueryItem(name: "web", value: "1")
        ]
        guard let url = comps.url else { throw NetdiskError.invalidURL }
        let (data, _) = try await session.data(for: URLRequest(url: url))
        let decoded = try JSONDecoder().decode(ListResponse.self, from: data)
        guard decoded.errno == 0 else { throw NetdiskError.api("errno \(decoded.errno)") }

        let files = (decoded.list ?? []).compactMap { item -> NetdiskFile? in
            let isDir = item.isdir == 1
            if !isDir {
                let ext = (item.name as NSString).pathExtension.lowercased()
                guard audioExts.contains(ext) else { return nil }  // 只留音频
            }
            return NetdiskFile(
                id: String(item.fs_id),
                name: item.name,
                path: item.path,
                isDir: isDir,
                size: item.size ?? 0,
                blockDuration: item.duration
            )
        }
        // 文件夹在前，音频在后；各自按名称排序
        return files.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// 拿下载链接。注意：返回的是跳转链接，不是直链；播放前需实测 AVPlayer 能否拉流。
    func downloadLink(fsID: String) async throws -> URL {
        guard let token = try? await auth.ensureValidToken() else { throw NetdiskError.authRequired }
        var comps = URLComponents(string: "https://pan.baidu.com/rest/2.0/xpan/multimedia")!
        comps.queryItems = [
            URLQueryItem(name: "method", value: "filemetas"),
            URLQueryItem(name: "access_token", value: token),
            URLQueryItem(name: "fsids", value: "[\(fsID)]"),
            URLQueryItem(name: "dlink", value: "1")
        ]
        guard let url = comps.url else { throw NetdiskError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("pan.baidu.com", forHTTPHeaderField: "Referer")
        request.setValue("ndisk", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: request)
        let decoded = try JSONDecoder().decode(MetaResponse.self, from: data)
        guard decoded.errno == 0, let link = decoded.list?.first?.dlink, !link.isEmpty else {
            throw NetdiskError.emptyDownloadLink
        }
        // dlink 需要拼接 access_token 才能访问
        let sep = link.contains("?") ? "&" : "?"
        guard let finalURL = URL(string: link + sep + "access_token=" + token) else {
            throw NetdiskError.invalidURL
        }
        return finalURL
    }

    /// 下载音频到本地 Documents/Audio。返回本地文件名。
    func downloadToLocal(file: NetdiskFile, progress: ((Double) -> Void)? = nil) async throws -> String {
        let remote = try await downloadLink(fsID: file.id)
        var request = URLRequest(url: remote)
        request.setValue("pan.baidu.com", forHTTPHeaderField: "Referer")

        let (tempURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NetdiskError.api("下载 HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        progress?(1.0)

        let safeName = sanitize(file.name)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let audioDir = docs.appendingPathComponent("Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let dest = audioDir.appendingPathComponent(safeName)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: tempURL, to: dest)
        return "Audio/\(safeName)"
    }

    /// 已下载文件的完整 URL。
    static func localURL(fileName: String) -> URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(fileName)
    }

    static func fileSizeOnDisk(fileName: String) -> Int64 {
        guard let url = localURL(fileName: fileName),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    private func sanitize(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension.lowercased()
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let clean = base.components(separatedBy: invalid).joined(separator: "_")
        return ext.isEmpty ? clean : "\(clean).\(ext)"
    }
}

// MARK: - API JSON 结构

private struct ListResponse: Decodable {
    let errno: Int
    let list: [ListFile]?
}

private struct ListFile: Decodable {
    let fs_id: Int64
    let name: String
    let path: String
    let isdir: Int
    let size: Int64?
    let duration: Int?
}

private struct MetaResponse: Decodable {
    let errno: Int
    let list: [MetaFile]?
}

private struct MetaFile: Decodable {
    let fs_id: Int64
    let dlink: String?
}
