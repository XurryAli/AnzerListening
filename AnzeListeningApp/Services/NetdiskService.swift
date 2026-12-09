import Foundation
import OSLog

// MARK: - 网盘数据模型（API 返回）

struct NetdiskFile: Identifiable, Hashable, Codable {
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
    /// 统一会话：会等待网络恢复并对瞬时错误重试，
    /// 避免网络抖动时列目录/取链接直接失败（之前的"一直下载超时"就源于此）。
    private let session = NetworkSession.shared
    private let audioExts = ["mp3", "m4a", "aac", "wav", "flac", "m4b"]

    init(auth: BaiduAuth) { self.auth = auth }

    /// 列目录。path 为绝对路径，必须在 rootPath 之内。
    /// 百度的递归接口 listall 使用 path 参数（不是 dir）；老接口 list 使用 dir。
    /// 这里按可用性依次尝试，避免某个端点/参数不兼容导致整个资源库为空。
    func list(path: String = BaiduConfig.rootPath) async throws -> [NetdiskFile] {
        guard let token = try? await auth.ensureValidToken() else { throw NetdiskError.authRequired }

        let listallExtras: [URLQueryItem] = [
            URLQueryItem(name: "recursion", value: "0"),
            URLQueryItem(name: "start", value: "0"),
            URLQueryItem(name: "limit", value: "1000")
        ]
        let candidates: [ListRequest] = [
            // 新应用推荐：/xpan/multimedia?method=listall&path=...
            ListRequest(endpoint: "https://pan.baidu.com/rest/2.0/xpan/multimedia",
                        method: "listall", pathKey: "path", path: path, extras: listallExtras),
            // 老接口兜底：/xpan/file?method=list&dir=...
            ListRequest(endpoint: "https://pan.baidu.com/rest/2.0/xpan/file",
                        method: "list", pathKey: "dir", path: path,
                        extras: [
                            URLQueryItem(name: "start", value: "0"),
                            URLQueryItem(name: "limit", value: "1000"),
                            URLQueryItem(name: "order", value: "name"),
                            URLQueryItem(name: "desc", value: "0"),
                            URLQueryItem(name: "web", value: "1")
                        ]),
            // 部分应用只支持递归列举；允许递归作为最后兜底
            ListRequest(endpoint: "https://pan.baidu.com/rest/2.0/xpan/multimedia",
                        method: "listall", pathKey: "path", path: path,
                        extras: [
                            URLQueryItem(name: "recursion", value: "1"),
                            URLQueryItem(name: "start", value: "0"),
                            URLQueryItem(name: "limit", value: "1000")
                        ]),
            // 兼容旧版本误用 dir 的调用方式
            ListRequest(endpoint: "https://pan.baidu.com/rest/2.0/xpan/multimedia",
                        method: "listall", pathKey: "dir", path: path, extras: listallExtras)
        ]

        var failures: [String] = []
        for candidate in candidates {
            guard var comps = URLComponents(string: candidate.endpoint) else { continue }
            comps.queryItems = [
                URLQueryItem(name: "method", value: candidate.method),
                URLQueryItem(name: "access_token", value: token),
                URLQueryItem(name: candidate.pathKey, value: candidate.path)
            ] + candidate.extras
            guard let url = comps.url else { continue }

            var request = URLRequest(url: url)
            request.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent")

            do {
                let (data, urlResponse) = try await session.data(for: request)
                let status = (urlResponse as? HTTPURLResponse)?.statusCode ?? -1
                let raw = String(data: data, encoding: .utf8) ?? ""
                let decoded: ListResponse
                do {
                    decoded = try JSONDecoder().decode(ListResponse.self, from: data)
                } catch {
                    failures.append("\(candidate.label) 解析失败(HTTP \(status))：\(error.localizedDescription)｜原始：\(String(raw.prefix(100)))")
                    continue
                }
                let code = decoded.errno ?? decoded.errorCode ?? -1
                guard code == 0 else {
                    // 百度 xpan 接口错误字段是 errmsg，老接口有时返回 error_msg
                    let message = decoded.errmsg ?? decoded.errorMsg ?? (raw.isEmpty ? "未知错误" : String(raw.prefix(100)))
                    failures.append("\(candidate.label) errno \(code)：\(message)")
                    continue
                }
                let files = (decoded.list ?? []).compactMap { item -> NetdiskFile? in
                    guard let name = item.name ?? item.serverFileName ?? item.filename,
                          let p = item.path,
                          let fsID = item.fs_id else { return nil }
                    let isDir = item.isdir == 1
                    if !isDir {
                        let ext = (name as NSString).pathExtension.lowercased()
                        guard self.audioExts.contains(ext) else { return nil }  // 只留音频
                    }
                    return NetdiskFile(
                        id: String(fsID), name: name, path: p, isDir: isDir,
                        size: item.size ?? 0, blockDuration: item.duration
                    )
                }
                // 文件夹在前，音频在后；各自按名称排序
                let sorted = files.sorted { a, b in
                    if a.isDir != b.isDir { return a.isDir }
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
                cacheList(sorted, for: path)
                return sorted
            } catch {
                failures.append("\(candidate.label) 网络错误：\(error.localizedDescription)")
                continue
            }
        }
        throw NetdiskError.api(failures.isEmpty ? "目录读取失败" : failures.joined(separator: "；"))
    }

    // MARK: - 目录缓存（弱网也能看到上次内容）

    private func cacheKey(for path: String) -> String { "netdisk.list.\(path)" }

    private func cacheList(_ files: [NetdiskFile], for path: String) {
        guard let data = try? JSONEncoder().encode(files) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey(for: path))
    }

    func cachedList(for path: String) -> [NetdiskFile] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey(for: path)),
              let files = try? JSONDecoder().decode([NetdiskFile].self, from: data) else { return [] }
        return files
    }

    /// 清空所有目录缓存。断开网盘时调用，避免"已断开但旧列表还在"。
    func clearCachedLists() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("netdisk.list.") {
            defaults.removeObject(forKey: key)
        }
    }

    /// 拿下载链接。注意：返回的是跳转链接，不是直链。
    /// 弱网下会重试两次，避免偶发的接口超时导致整首歌下不下来。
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

        var lastError: Error = NetdiskError.emptyDownloadLink
        for attempt in 0..<3 {
            var request = URLRequest(url: url)
            request.setValue("https://pan.baidu.com/", forHTTPHeaderField: "Referer")
            request.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 30
            request.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (data, _) = try await session.data(for: request)
                let decoded = try JSONDecoder().decode(MetaResponse.self, from: data)
                guard decoded.errno == 0, let link = decoded.list?.first?.dlink, !link.isEmpty else {
                    throw NetdiskError.emptyDownloadLink
                }
                // dlink 需要拼接 access_token；302 跳转与 header 注入由 FileDownloader 负责
                let sep = link.contains("?") ? "&" : "?"
                guard let dlinkURL = URL(string: link + sep + "access_token=" + token) else {
                    throw NetdiskError.invalidURL
                }
                return dlinkURL
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
            }
        }
        throw lastError
    }

    /// 百度 dlink 是 302 跳转链接。用 URLSession 跟随跳转拿到最终 CDN 地址，
    /// 交给 AVPlayer 直接播（CDN 直链带签名，通常不需要额外 header），
    /// 这样最稳、起播最快；失败再退回 StreamResourceLoader 注入 header 的方式。
    func resolvePlayableURL(_ url: URL) async -> URL {
        // 先用 Range GET 走一遍 302（HEAD 常被百度拒绝）
        var ranged = URLRequest(url: url)
        ranged.httpMethod = "GET"
        ranged.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent")
        ranged.setValue("https://pan.baidu.com/", forHTTPHeaderField: "Referer")
        ranged.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        ranged.timeoutInterval = 10
        do {
            let (_, response) = try await session.data(for: ranged)
            if let final = response.url, final.absoluteString != url.absoluteString {
                return final
            }
        } catch {
            logger.error("dlink 跳转解析失败：\(error.localizedDescription)")
        }
        return url
    }

    /// 下载音频到本地 Documents/Audio。返回本地文件名。
    func downloadToLocal(file: NetdiskFile, progress: ((Double) -> Void)? = nil) async throws -> String {
        let remote = try await downloadLink(fsID: file.id)
        var request = URLRequest(url: remote)
        request.setValue("https://pan.baidu.com/", forHTTPHeaderField: "Referer")
        request.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent")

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

// MARK: - 列目录请求变体

private struct ListRequest {
    let endpoint: String
    let method: String
    let pathKey: String
    let path: String
    let extras: [URLQueryItem]

    var label: String {
        let endpointName = (endpoint as NSString).lastPathComponent
        return "\(endpointName)/\(method)(\(pathKey))"
    }
}

// MARK: - API JSON 结构

private struct ListResponse: Decodable {
    // 百度 xpan 接口常见错误字段为 errmsg；老接口可能返回 error_msg / error_code。
    // 字段全部可选，避免任一返回形态导致整体解码失败。
    let errno: Int?
    let errmsg: String?
    let errorMsg: String?
    let errorCode: Int?
    let list: [ListFile]?

    enum CodingKeys: String, CodingKey {
        case errno, list, errmsg
        case errorMsg = "error_msg"
        case errorCode = "error_code"
    }
}

private struct ListFile: Decodable {
    let fs_id: Int64?
    let name: String?
    let serverFileName: String?
    let filename: String?
    let path: String?
    let isdir: Int?
    let size: Int64?
    let duration: Int?

    enum CodingKeys: String, CodingKey {
        case fs_id, name, filename, path, isdir, size, duration
        case serverFileName = "server_filename"
    }
}

private struct MetaResponse: Decodable {
    let errno: Int
    let list: [MetaFile]?
}

private struct MetaFile: Decodable {
    let fs_id: Int64
    let dlink: String?
}
