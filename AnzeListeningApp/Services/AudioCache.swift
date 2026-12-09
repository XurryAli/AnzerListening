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

    /// 同一个 key 的并发下载合并成一次。
    /// 之前没有这层：试听和「下载」按钮可能同时触发同一首音频，
    /// 两个下载器写同一个目标文件，结果互相覆盖出半个文件——缓存"完成"了却播不了。
    private var inFlight: [String: Task<URL, Error>] = [:]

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
    /// 只有**真的是音频**才算命中：之前只判断大小 > 1KB，
    /// 网盘返回的报错 HTML / JSON 也会被当成有效缓存，于是"缓存完成却播不了"。
    nonisolated func cachedURL(fileName: String) -> URL? {
        AudioCache.cachedFileURL(fileName: fileName)
    }

    /// 静态版本：视图层不方便碰 MainActor 的 `shared`，直接用这个。
    nonisolated static func cachedFileURL(fileName: String) -> URL? {
        let name = (fileName as NSString).lastPathComponent
        guard !name.isEmpty else { return nil }
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 2048 else {
            // 太小说明是失败产生的残片，直接清掉
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard looksLikeAudio(url) else {
            // 下到的可能是网盘的错误页 / JSON，留在缓存里只会一直播不了
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    /// 视图层用：这份音频是否已在本地且可播放
    nonisolated static func hasCached(fileName: String?) -> Bool {
        guard let fileName, !fileName.isEmpty else { return false }
        return cachedFileURL(fileName: fileName) != nil
    }

    /// 读文件头判断是不是真音频。
    /// 覆盖 mp3(ID3/帧同步)、m4a/aac(ftyp)、wav(RIFF)、flac(fLaC)、ogg(OggS)。
    nonisolated static func looksLikeAudio(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12), head.count >= 4 else { return false }
        let bytes = [UInt8](head)

        // ID3v2 标签：mp3 最常见
        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { return true }
        // MPEG 帧同步：0xFF 后跟 0xE0 以上
        if bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 { return true }
        // ISO BMFF（m4a / aac / m4b）：第 4~7 字节是 "ftyp"
        if bytes.count >= 8,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { return true }
        // RIFF....WAVE
        if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46 { return true }
        // fLaC
        if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 { return true }
        // OggS
        if bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 { return true }
        return false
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

        // 同一个文件已经在下载：直接等它，不要再开一个下载器抢写同一个文件。
        // 按 fileName 去重（而不是 key），否则「试听」和「下载」用不同 key
        // 仍会并发写同一个目标文件，缓存"完成"了却播不了。
        if let running = inFlight[fileName] {
            return try await running.value
        }

        let task = Task<URL, Error> { @MainActor in
            try await self.performDownload(key: key, fileName: fileName,
                                           remoteURL: remoteURL, onProgress: onProgress)
        }
        inFlight[fileName] = task
        defer { inFlight[fileName] = nil }
        return try await task.value
    }

    private func performDownload(
        key: String,
        fileName: String,
        remoteURL: @escaping @MainActor () async throws -> URL,
        onProgress: ((Double) -> Void)?
    ) async throws -> URL {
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

        var lastError: Error = AudioCacheError.invalidFile
        // 百度 CDN 对 header 敏感：官方 UA → 浏览器 UA，各试一次
        for headers in [AudioCache.panHeaders, AudioCache.browserHeaders] {
            do {
                try await runDownload(remote: remote, dest: dest, key: key,
                                      headers: headers, onProgress: onProgress)
                if let url = cachedURL(fileName: fileName) {
                    logger.info("下载完成：\(fileName, privacy: .public)")
                    return url
                }
                // 下完了却不是音频：大概是网盘返回了错误页，换 header 再试
                lastError = AudioCacheError.notAudio
                try? FileManager.default.removeItem(at: dest)
            } catch {
                lastError = error
                try? FileManager.default.removeItem(at: dest)
                logger.error("下载失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        throw lastError
    }

    static let panHeaders: [String: String] = [
        "User-Agent": "pan.baidu.com",
        "Referer": "https://pan.baidu.com/"
    ]

    static let browserHeaders: [String: String] = [
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
        "Referer": "https://pan.baidu.com/"
    ]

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
        keepers.removeAll { !$0.isRunning }
    }

    /// 正在下载的 downloader 强引用池
    private var keepers: [FileDownloader] = []
}

enum AudioCacheError: LocalizedError {
    case invalidFile
    case notAudio
    case http(Int)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "音频文件不完整，请重试"
        case .notAudio: return "下载到的不是音频，链接可能已过期，请重新连接百度网盘后再试"
        case .http(let code):
            if code == 403 { return "没有权限访问这个音频（403），请重新连接百度网盘" }
            if code == 401 { return "网盘登录已过期，请重新连接百度网盘" }
            return "服务器返回 \(code)"
        case .cancelled: return "已取消下载"
        }
    }
}

/// 单文件下载器：URLSessionDownloadDelegate。
///
/// 用系统的 download task 而不是自己拼 data task：系统负责落盘、重定向与断点，
/// 之前手写 data task 在跨域 302 时会丢 header，表现就是"一直下载超时"。
/// 另外在 `willPerformHTTPRedirection` 里把鉴权 header 重新注入到跳转后的请求上，
/// 这是百度 CDN 能真正下到文件的关键。
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let remote: URL
    private let destination: URL
    private let headers: [String: String]
    private let onProgress: (Double) -> Void
    private let completion: (Result<Void, Error>) -> Void

    private var session: URLSession!
    private var task: URLSessionDownloadTask?
    private var finished = false
    private var statusCode = 0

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
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start() {
        var request = URLRequest(url: remote)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.downloadTask(with: request)
        self.task = task
        task.resume()
    }

    func cancel() {
        task?.cancel()
        finish(.failure(AudioCacheError.cancelled))
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard !finished, totalBytesExpectedToWrite > 0 else { return }
        let value = min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        onProgress(value)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // 系统临时文件在回调结束就会被删，必须立刻搬走
        if let http = downloadTask.response as? HTTPURLResponse {
            statusCode = http.statusCode
            guard (200...299).contains(http.statusCode) else {
                finish(.failure(AudioCacheError.http(http.statusCode)))
                return
            }
        }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            finish(.failure(AudioCacheError.invalidFile))
            return
        }
        onProgress(1.0)
        finish(.success(()))
    }

    /// 关键：302 跳转到 CDN 后，把鉴权 header 重新贴上，否则 CDN 直接拒绝。
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        var redirected = request
        for (key, value) in headers { redirected.setValue(value, forHTTPHeaderField: key) }
        redirected.timeoutInterval = 60
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        if let error {
            finish(.failure(error))
        } else if statusCode == 0,
                  let http = task.response as? HTTPURLResponse,
                  !(200...299).contains(http.statusCode) {
            finish(.failure(AudioCacheError.http(http.statusCode)))
        } else {
            // didFinishDownloadingTo 已经处理过；这里兜底
            finish(.success(()))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        session.invalidateAndCancel()
        completion(result)
    }
}
