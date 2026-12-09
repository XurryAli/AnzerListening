import Foundation
import OSLog

/// 音频本地缓存。
///
/// 为什么不用 AVPlayer 直接播网盘链接：
/// 百度 dlink 是 302 跳转 + 鉴权 header（User-Agent / Referer / access_token）的组合，
/// AVPlayer 的流式请求会丢 header、对 Range 要求苛刻，实测经常出现
/// "The operation could not be completed"、时长 0:00、一点声音都没有。
///
/// 所以统一策略：**先落到本地文件，再用 AVPlayer 播 file://**。
/// 一次下载，之后秒开，还能离线熏听；下载过程有进度，不会出现"点了没反应"。
@MainActor
final class AudioCache: ObservableObject {
    static let shared = AudioCache()

    /// key（一般是 trackID）→ 0...1 的下载进度
    @Published private(set) var progress: [String: Double] = [:]
    /// 当前正在下载的 key 集合，用于 UI 判断
    @Published private(set) var downloading: Set<String> = []

    private let logger = Logger(subsystem: "com.anze.listening", category: "cache")

    // MARK: - 目录

    /// Documents/Audio（与「已下载」页共用，卸载重装前一直有效）
    nonisolated static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Audio", isDirectory: true)
    }

    nonisolated func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
    }

    /// 由标题推断一个安全的本地文件名（保留扩展名，默认 mp3）
    nonisolated static func fileName(for title: String, remotePath: String? = nil) -> String {
        let source = remotePath?.isEmpty == false ? remotePath! : title
        let ext = (source as NSString).pathExtension.lowercased()
        let safeExt = ["mp3", "m4a", "aac", "wav", "flac", "m4b"].contains(ext) ? ext : "mp3"
        let base = (title as NSString).deletingPathExtension
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let clean = base.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        let finalBase = clean.isEmpty ? UUID().uuidString : String(clean.prefix(80))
        return "\(finalBase).\(safeExt)"
    }

    /// 已存在的本地文件（fileName 形如 "Audio/xxx.mp3" 或 "xxx.mp3"）
    nonisolated func cachedURL(fileName: String) -> URL? {
        let name = (fileName as NSString).lastPathComponent
        guard !name.isEmpty else { return nil }
        let url = Self.directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 1024 else { return nil }   // 太小说明是失败产生的残片
        return url
    }

    nonisolated func remove(fileName: String) {
        let name = (fileName as NSString).lastPathComponent
        let url = Self.directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
    }

    func progressValue(for key: String) -> Double? { progress[key] }
    func isDownloading(_ key: String) -> Bool { downloading.contains(key) }

    // MARK: - 下载

    /// 确保本地有这份音频；没有就下载。
    /// - Parameters:
    ///   - key: 进度标识（trackID）
    ///   - fileName: 目标文件名（不含目录）
    ///   - remoteURL: 延迟获取真实下载地址（dlink），只有真要下载时才会调用
    ///   - onProgress: 0...1 进度回调（主线程）
    /// - Returns: 本地文件 URL
    func ensureLocal(
        key: String,
        fileName: String,
        remoteURL: @escaping @MainActor () async throws -> URL,
        onProgress: ((Double) -> Void)? = nil
    ) async throws -> URL {
        if let cached = cachedURL(fileName: fileName) { return cached }

        try ensureDirectory()
        progress[key] = 0
        downloading.insert(key)
        defer {
            downloading.remove(key)
            progress[key] = nil
        }

        let remote = try await remoteURL()
        let dest = Self.directory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: dest)

        logger.info("开始下载：\(fileName, privacy: .public)")

        // 百度 CDN 对 header 敏感：先用官方 UA，被拒就换浏览器 UA 再试一次
        do {
            try await runDownload(remote: remote, dest: dest, key: key,
                                  headers: ["User-Agent": "pan.baidu.com",
                                            "Referer": "https://pan.baidu.com/"],
                                  onProgress: onProgress)
        } catch {
            if let cacheError = error as? AudioCacheError, case .http = cacheError {
                logger.info("首次下载失败，换浏览器 UA 重试")
                try await runDownload(remote: remote, dest: dest, key: key,
                                      headers: ["User-Agent": AudioCache.browserUA,
                                                "Referer": "https://pan.baidu.com/"],
                                      onProgress: onProgress)
            } else {
                throw error
            }
        }

        keepers.removeAll { !$0.isRunning }
        guard let url = cachedURL(fileName: fileName) else {
            throw AudioCacheError.invalidFile
        }
        logger.info("下载完成：\(fileName, privacy: .public)")
        return url
    }

    private static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private func runDownload(
        remote: URL,
        dest: URL,
        key: String,
        headers: [String: String],
        onProgress: ((Double) -> Void)?
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let downloader = FileDownloader(
                remote: remote,
                destination: dest,
                headers: headers,
                onProgress: { value in
                    Task { @MainActor in
                        self.progress[key] = value
                        onProgress?(value)
                    }
                },
                completion: { result in
                    continuation.resume(with: result)
                }
            )
            downloader.start()
            // 保持引用到下载结束（否则会被提前释放）
            self.keepers.append(downloader)
        }
    }

    /// 正在下载的 downloader 强引用池
    private var keepers: [FileDownloader] = []
}

enum AudioCacheError: LocalizedError {
    case invalidFile
    case http(Int)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "音频文件不完整，请重试"
        case .http(let code): return code == 403 ? "没有权限访问这个音频（403），请重新连接百度网盘" : "服务器返回 \(code)"
        case .cancelled: return "已取消下载"
        }
    }
}

/// 单文件下载器：URLSessionDataDelegate 逐块写盘，可以拿到真实进度。
final class FileDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let remote: URL
    private let destination: URL
    private let headers: [String: String]
    private let onProgress: (Double) -> Void
    private let completion: (Result<Void, Error>) -> Void

    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var expected: Int64 = 0
    private var received: Int64 = 0
    private var finished = false
    /// 先写临时文件，成功后再改名，避免并发/中断留下半个文件
    private lazy var tempURL = destination.appendingPathExtension("part-\(UUID().uuidString)")

    var isRunning: Bool { !finished }

    init(remote: URL,
         destination: URL,
         headers: [String: String],
         onProgress: @escaping (Double) -> Void,
         completion: @escaping (Result<Void, Error>) -> Void) {
        self.remote = remote
        self.destination = destination
        self.headers = headers
        self.onProgress = onProgress
        self.completion = completion
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start() {
        var request = URLRequest(url: remote)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.timeoutInterval = 30
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    func cancel() {
        task?.cancel()
        finish(.failure(AudioCacheError.cancelled))
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                completionHandler(.cancel)
                finish(.failure(AudioCacheError.http(http.statusCode)))
                return
            }
            expected = http.expectedContentLength
            if let range = http.allHeaderFields["Content-Range"] as? String,
               let total = range.split(separator: "/").last, let value = Int64(total) {
                expected = value
            }
        }
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        handle = try? FileHandle(forWritingTo: tempURL)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
        try? handle?.write(data)
        received += Int64(data.count)
        if expected > 0 {
            let value = min(1.0, Double(received) / Double(expected))
            onProgress(value)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        } else if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(AudioCacheError.http(http.statusCode)))
        } else if received <= 1024 {
            finish(.failure(AudioCacheError.invalidFile))
        } else {
            onProgress(1.0)
            finish(.success(()))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        try? handle?.close()
        handle = nil
        switch result {
        case .success:
            // 写完整了才落成正式文件名
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: tempURL, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                session.invalidateAndCancel()
                completion(.failure(AudioCacheError.invalidFile))
                return
            }
        case .failure:
            try? FileManager.default.removeItem(at: tempURL)
        }
        session.invalidateAndCancel()
        completion(result)
    }
}
