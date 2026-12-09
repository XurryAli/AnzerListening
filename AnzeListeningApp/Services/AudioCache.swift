import Foundation
import OSLog

/// 下载完成后的本地音频。
/// `fileName` 是**真实落盘名**：如果下到的是 m4a 而请求的是 mp3，
/// 这里会给出 `xxx.m4a`，调用方必须把它存进 `Track.localFileName`。
struct CachedAudio {
    let url: URL
    let fileName: String
}

/// 音频本地缓存。
///
/// 为什么不用 AVPlayer 直接播网盘链接：
/// 百度 dlink 是 302 跳转 + 鉴权 header（User-Agent / Referer / access_token）的组合，
/// AVPlayer 的流式请求会丢 header、对 Range 要求苛刻，实测经常出现
/// "The operation could not be completed"、时长 0:00、一点声音都没有。
///
/// 所以统一策略：**先落到本地文件，再用 AVPlayer 播 file://**。
/// 一次下载，之后秒开，还能离线熏听；下载过程有进度，不会出现"点了没反应"。
///
/// 关键约定（都是踩过的坑）：
/// 1. **读缓存绝不能有副作用**。以前 `cachedFileURL` 校验不过会顺手删文件，
///    结果"已下载的音频一点播放就被删掉重下"。现在读路径只判断、不删除。
/// 2. **进度按文件名统一发布**。以前每个调用方各自维护进度，后加入的调用方
///    拿不到回调，于是资源页显示 0%、播放条显示 82%，家长以为下错文件。
/// 3. **同文件严格串行**，且**下载完成前不碰目标文件**，避免播放器正读着文件被换掉。
@MainActor
final class AudioCache: ObservableObject {
    static let shared = AudioCache()

    /// 文件名 → 0...1 的下载进度（唯一进度来源，所有页面都读这个）
    @Published private(set) var progress: [String: Double] = [:]
    /// 正在下载的文件名集合
    @Published private(set) var downloading: Set<String> = []

    private let logger = Logger(subsystem: "com.anze.listening", category: "cache")

    /// 同一个文件名的并发下载合并成一次。
    private var inFlight: [String: Task<CachedAudio, Error>] = [:]
    /// 进度观察者：后加入的调用方也能收到同一个下载的进度
    private var observers: [String: [UUID: (Double) -> Void]] = [:]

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

    // MARK: - 读缓存（无副作用）

    /// 已存在的本地文件（fileName 形如 "Audio/xxx.mp3" 或 "xxx.mp3"）。
    /// **只判断、不删除**：删文件是下载路径的事，读路径绝不改动磁盘。
    nonisolated func cachedURL(fileName: String) -> URL? {
        AudioCache.cachedFileURL(fileName: fileName)
    }

    /// 同名文件可能的落盘名。
    /// 下载时会按真实容器把后缀写成 mp3/m4a/flac…，所以查找要愿意换后缀试，
    /// 否则「明明下过，界面却说没下载」。
    nonisolated static func candidateNames(for fileName: String) -> [String] {
        let name = (fileName as NSString).lastPathComponent
        guard !name.isEmpty else { return [] }
        let currentExt = (name as NSString).pathExtension.lowercased()
        let base = (name as NSString).deletingPathExtension
        guard !base.isEmpty else { return [name] }
        var list = [name]
        for ext in AudioFileInspector.candidateExtensions where ext != currentExt {
            list.append("\(base).\(ext)")
        }
        return list
    }

    nonisolated static func cachedFileURL(fileName: String) -> URL? {
        for name in candidateNames(for: fileName) {
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 2048 else { continue }
            // 只做初筛（是音频容器、且 iOS 有解码器）。
            // 能不能真的播出声音，由下载时的 canDecode 与播放前的一次校验决定。
            guard let info = AudioFileInspector.inspect(url), info.playable else { continue }
            // **后缀必须和真实容器一致**：AVFoundation 是按后缀挑 demuxer 的，
            // 一个装着 m4a 的 "xxx.mp3" 会被判成解码失败（-11800）。
            // 后缀不对就当没下过，让下载路径按真实容器重存一份。
            let diskExt = url.pathExtension.lowercased()
            if info.ext != diskExt, AudioFileInspector.supportedExtensions.contains(info.ext) {
                continue
            }
            return url
        }
        return nil
    }

    /// 视图层用：这份音频是否已在本地（魔数层面）
    nonisolated static func hasCached(fileName: String?) -> Bool {
        guard let fileName, !fileName.isEmpty else { return false }
        return cachedFileURL(fileName: fileName) != nil
    }

    /// 读文件头判断是不是真音频（初筛，很快）。
    /// 覆盖 mp3(ID3/帧同步)、m4a/aac(ftyp)、wav(RIFF)、flac(fLaC)、ogg(OggS)。
    nonisolated static func looksLikeAudio(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12), head.count >= 4 else { return false }
        let bytes = [UInt8](head)

        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { return true }          // ID3v2
        if bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 { return true }                    // MPEG 帧同步
        if bytes.count >= 8,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { return true }  // ftyp
        if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46 { return true }  // RIFF
        if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 { return true }  // fLaC
        if bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 { return true }  // OggS
        return false
    }

    /// 校验下载结果（**只看确定性指标**：大小、容器、与网盘登记大小对比）。
    /// 真正的"能不能播"由 `AudioFileInspector.canDecode` 负责。
    nonisolated static func validate(_ url: URL, expectedSize: Int64) -> AudioCacheError? {
        guard let info = AudioFileInspector.inspect(url) else { return .invalidFile }
        guard info.size > 2048 else { return .invalidFile }
        guard info.playable else { return .unsupportedFormat(info.displayName) }
        // 网盘登记了大小就必须是完整文件（留 2% 容差给 ID3/封面等尾部差异）
        if expectedSize > 0, info.size < Int64(Double(expectedSize) * 0.98) {
            return .truncated(got: info.size, expected: expectedSize)
        }
        return nil
    }

    /// 把真实落盘名里的后缀换成嗅出来的容器后缀（不在支持列表里就保持原样）
    nonisolated static func resolvedFileName(_ fileName: String, withExtension ext: String?) -> String {
        let name = (fileName as NSString).lastPathComponent
        guard let ext, !ext.isEmpty,
              AudioFileInspector.supportedExtensions.contains(ext) else { return name }
        if (name as NSString).pathExtension.lowercased() == ext { return name }
        let base = (name as NSString).deletingPathExtension
        guard !base.isEmpty else { return name }
        return "\(base).\(ext)"
    }

    /// 用「删掉再改名」而不是 `replaceItemAt`。
    /// `replaceItemAt` 在「目标文件正被 AVPlayer 打开」时会留下读得到文件名、
    /// 内容却是旧残片的怪状态（正是"下完了却播不了"的一个来源）。
    /// POSIX 的 unlink 语义保证：正在读的文件描述符不会因为改名/删除而失效，
    /// 所以播放中的文件被替换是安全的。
    nonisolated static func commit(staging: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }
        try fm.moveItem(at: staging, to: destination)
    }

    nonisolated func remove(fileName: String) {
        for name in Self.candidateNames(for: fileName) {
            try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent(name))
        }
    }

    func progressValue(forFile fileName: String) -> Double? { progress[(fileName as NSString).lastPathComponent] }
    func isDownloadingFile(_ fileName: String) -> Bool { downloading.contains((fileName as NSString).lastPathComponent) }

    // MARK: - 下载

    /// 确保本地有这份音频；没有就下载。
    /// - Parameters:
    ///   - fileName: 请求的文件名（不含目录）——**去重与进度都以它为 key**
    ///   - expectedSize: 网盘登记的文件大小（字节）。>0 时用于判断是否下完整。
    ///   - remoteURL: 延迟获取真实下载地址（dlink），只有真要下载时才会调用
    ///   - onProgress: 0...1 进度回调（主线程）。后加入的调用方同样能收到进度。
    /// - Returns: 本地文件（**fileName 是真实落盘名**，后缀可能和请求的不一样）
    func ensureLocal(
        fileName: String,
        expectedSize: Int64 = 0,
        remoteURL: @escaping @MainActor () async throws -> URL,
        onProgress: ((Double) -> Void)? = nil
    ) async throws -> CachedAudio {
        let name = (fileName as NSString).lastPathComponent

        if let cached = cachedURL(fileName: name) {
            return CachedAudio(url: cached, fileName: cached.lastPathComponent)
        }

        // 登记进度观察者：不管是发起方还是后来加入的，都能拿到同一个下载的进度
        let observerID = UUID()
        if let onProgress { observers[name, default: [:]][observerID] = onProgress }
        defer { observers[name]?[observerID] = nil }

        if let running = inFlight[name] {
            return try await running.value
        }

        let task = Task<CachedAudio, Error> { @MainActor in
            try await self.performDownload(fileName: name, expectedSize: expectedSize, remoteURL: remoteURL)
        }
        inFlight[name] = task
        defer { inFlight[name] = nil }
        return try await task.value
    }

    private func notify(_ name: String, _ value: Double) {
        progress[name] = value
        for (_, callback) in observers[name] ?? [:] { callback(value) }
    }

    private func performDownload(
        fileName: String,
        expectedSize: Int64,
        remoteURL: @escaping @MainActor () async throws -> URL
    ) async throws -> CachedAudio {
        try ensureDirectory()
        progress[fileName] = 0
        downloading.insert(fileName)
        defer {
            downloading.remove(fileName)
            progress[fileName] = nil
        }

        let remote = try await remoteURL()
        logger.info("开始下载：\(fileName, privacy: .public)")

        var lastError: Error = AudioCacheError.invalidFile
        // 百度 CDN 对 header 敏感：官方 UA → 浏览器 UA，各试一次
        for headers in [AudioCache.panHeaders, AudioCache.browserHeaders] {
            // 每次尝试都下到独立的临时文件，校验不过就丢弃，
            // **绝不动已经存在的正式文件**（它可能正是家长已经下好、正在播的那一份）。
            let staging = Self.directory.appendingPathComponent(".\(UUID().uuidString).part")
            do {
                try await runDownload(remote: remote, dest: staging, fileName: fileName, headers: headers)
                if let problem = Self.validate(staging, expectedSize: expectedSize) {
                    lastError = problem
                    try? FileManager.default.removeItem(at: staging)
                    logger.error("下载结果不合格：\(problem.errorDescription ?? "", privacy: .public)")
                    continue
                }

                // 关键一步：把临时文件改成**真实容器后缀**再交给系统解码校验。
                // AVFoundation 是按扩展名挑 demuxer 的，`.part` 一律不认 ——
                // 旧版就是拿 .part 做深校验，把所有好文件都判成"不可播"才删文件死循环的。
                let info = AudioFileInspector.inspect(staging)
                let probe = Self.directory.appendingPathComponent(".\(UUID().uuidString).\(info?.ext ?? "mp3")")
                try? FileManager.default.removeItem(at: probe)
                try FileManager.default.moveItem(at: staging, to: probe)

                let verdict = await AudioFileInspector.canDecode(probe)
                guard verdict.ok else {
                    try? FileManager.default.removeItem(at: probe)
                    let format = info?.displayName ?? "未知格式"
                    lastError = AudioCacheError.undecodable(format: format, detail: verdict.detail)
                    logger.error("下载到的文件解不开：\(format, privacy: .public) / \(verdict.detail, privacy: .public)")
                    continue
                }

                let finalName = Self.resolvedFileName(fileName, withExtension: info?.ext)
                let dest = Self.directory.appendingPathComponent(finalName)
                try Self.commit(staging: probe, to: dest)
                logger.info("下载完成：\(finalName, privacy: .public)，时长 \(verdict.duration, privacy: .public) 秒")
                return CachedAudio(url: dest, fileName: finalName)
            } catch {
                lastError = error
                try? FileManager.default.removeItem(at: staging)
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
        fileName: String,
        headers: [String: String]
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let downloader = FileDownloader(
                remote: remote,
                destination: dest,
                headers: headers,
                onProgress: { [weak self] value in
                    Task { @MainActor in self?.notify(fileName, value) }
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
    case unsupportedFormat(String)
    case undecodable(format: String, detail: String)
    case truncated(got: Int64, expected: Int64)
    case http(Int)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "音频文件不完整，请重试"
        case .notAudio: return "下载到的不是可播放的音频，链接可能已过期，请重新连接百度网盘后再试"
        case .unsupportedFormat(let format):
            return "这个文件是 \(format) 格式，iPhone 无法播放。请在百度网盘里换成 MP3 或 M4A 的版本"
        case .undecodable(let format, let detail):
            return "下载到的 \(format) 文件系统解不开（\(detail)），可能是文件本身损坏，请重新连接百度网盘再试"
        case .truncated(let got, let expected):
            let gotMB = String(format: "%.1f", Double(got) / 1024 / 1024)
            let expMB = String(format: "%.1f", Double(expected) / 1024 / 1024)
            return "音频只下到 \(gotMB) MB（应为 \(expMB) MB），网络中断了，请重试"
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
/// 另外在 `willPerformHTTPRedirection` 里把鉴权 header 重新注入到跳转请求上，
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
        // 网络短暂不可用时等待恢复，而不是立刻报"下载失败"。
        // 百度 CDN 偶发抖动时，这一项能把"下载超时"变成"稍慢但成功"。
        config.waitsForConnectivity = true
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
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
        // destination 现在是调用方给定的**独立临时文件**（.uuid.part），
        // 校验与替换成正式文件由 AudioCache 负责，这里只负责把数据落到位。
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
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
