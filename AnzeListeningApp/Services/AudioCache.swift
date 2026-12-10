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
    /// 已暂停的下载：相对路径 → 停下时的进度（「下载中」里显示成可继续的条目）
    @Published private(set) var paused: [String: Double] = [:]

    private let logger = Logger(subsystem: "com.anze.listening", category: "cache")

    /// 同一个文件名的并发下载合并成一次。
    private var inFlight: [String: Task<CachedAudio, Error>] = [:]
    /// 进度观察者：后加入的调用方也能收到同一个下载的进度
    private var observers: [String: [UUID: (Double) -> Void]] = [:]
    /// 当前正在跑的下载器（暂停/取消要能找到它）
    private var downloaders: [String: FileDownloader] = [:]
    /// 断点续传数据：暂停时由 URLSession 生成，继续时喂回去
    private var resumeStore: [String: Data] = [:]

    // MARK: - 目录
    //
    // 落盘结构和网盘目录**一一对应**，下载多了才不会全堆在一起：
    //   /apps/安泽听力宝/Unit 1/a.mp3  →  Documents/Audio/Unit 1/a.mp3
    //   /apps/安泽听力宝/Unit 1/补充/b.mp3 →  Documents/Audio/Unit 1/补充/b.mp3
    // 顶层文件仍然是 Documents/Audio/a.mp3，和旧版完全一致 ——
    // 历史下载留在原地也能照常读（见 `cachedFileURL` 的平铺兜底）。

    /// Documents/Audio（与「已下载」页共用，卸载重装前一直有效）
    nonisolated static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Audio", isDirectory: true)
    }

    nonisolated func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
    }

    /// 统一成"相对 Documents/Audio 的路径"：
    /// `Track.localFileName` 存的是 `Audio/Unit 1/a.mp3`，而缓存内部一律用它后面的部分。
    nonisolated static func relativeName(_ fileName: String) -> String {
        var name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("Audio/") { name = String(name.dropFirst("Audio/".count)) }
        while name.hasPrefix("/") { name.removeFirst() }
        return name
    }

    /// 单个目录名的安全化（网盘目录名可能带 `/`、`:` 这类字符）
    nonisolated static func sanitizeComponent(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let clean = raw.components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        if clean.isEmpty || clean == "." || clean == ".." { return "" }
        return String(clean.prefix(60))
    }

    /// 网盘绝对路径 → 本地相对路径（含网盘里的子目录）
    ///
    /// 只保留 `BaiduConfig.rootPath` **下面**的层级：
    /// 根目录直接放文件时就是 `a.mp3`（等同旧版），一级子目录是 `Unit 1/a.mp3`。
    nonisolated static func relativePath(forName name: String, remotePath: String) -> String {
        let file = fileName(for: name, remotePath: remotePath)
        var relative = remotePath
        if relative.hasPrefix(BaiduConfig.rootPath) {
            relative = String(relative.dropFirst(BaiduConfig.rootPath.count))
        }
        let components = relative.split(separator: "/").map(String.init)
        // 最后一段是文件名本身，它已经由 `fileName(for:)` 生成过了
        guard components.count > 1 else { return file }
        let folders = components.dropLast().map(sanitizeComponent).filter { !$0.isEmpty }
        guard !folders.isEmpty else { return file }
        return (folders + [file]).joined(separator: "/")
    }

    /// 本地文件 URL → 相对 Documents/Audio 的路径。
    /// 给"这次会话已经验过能解码"这类缓存当 key 用 —— 用纯文件名会让
    /// 两个不同目录下的同名文件互相顶掉。
    nonisolated static func relativeName(for url: URL) -> String {
        let base = directory.path
        let path = url.path
        guard path.hasPrefix(base) else { return url.lastPathComponent }
        var relative = String(path.dropFirst(base.count))
        while relative.hasPrefix("/") { relative.removeFirst() }
        return relative
    }

    /// 由标题推断一个安全的本地文件名（保留扩展名，默认 mp3）——**只有文件名，不含目录**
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

    /// 确保某个相对路径的父目录存在（下载前调用）
    nonisolated static func ensureFolder(for relative: String) throws {
        let folder = (relativeName(relative) as NSString).deletingLastPathComponent
        guard !folder.isEmpty, folder != "." else { return }
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(folder),
                                                withIntermediateDirectories: true)
    }

    /// 删完文件顺手清掉变空的目录，避免留下空文件夹
    nonisolated static func pruneEmptyFolders(under relativeFolder: String) {
        let folder = relativeName(relativeFolder)
        guard !folder.isEmpty, folder != "." else { return }
        var url = directory.appendingPathComponent(folder)
        while url.path.count > directory.path.count {
            guard let contents = try? FileManager.default.contentsOfDirectory(atPath: url.path),
                  contents.isEmpty else { return }
            try? FileManager.default.removeItem(at: url)
            url = url.deletingLastPathComponent()
        }
    }

    // MARK: - 读缓存（无副作用）

    /// 已存在的本地文件（fileName 形如 "Audio/Unit 1/xxx.mp3" 或 "xxx.mp3"）。
    /// **只判断、不删除**：删文件是下载路径的事，读路径绝不改动磁盘。
    nonisolated func cachedURL(fileName: String) -> URL? {
        AudioCache.cachedFileURL(fileName: fileName)
    }

    /// 同名文件可能的落盘名（**保留目录部分**）。
    /// 下载时会按真实容器把后缀写成 mp3/m4a/flac…，所以查找要愿意换后缀试，
    /// 否则「明明下过，界面却说没下载」。
    nonisolated static func candidateNames(for fileName: String) -> [String] {
        let relative = relativeName(fileName)
        let dir = (relative as NSString).deletingLastPathComponent
        let name = (relative as NSString).lastPathComponent
        guard !name.isEmpty else { return [] }
        let join: (String) -> String = { dir.isEmpty || dir == "." ? $0 : "\(dir)/\($0)" }
        let currentExt = (name as NSString).pathExtension.lowercased()
        let base = (name as NSString).deletingPathExtension
        guard !base.isEmpty else { return [join(name)] }
        var list = [join(name)]
        for ext in AudioFileInspector.candidateExtensions where ext != currentExt {
            list.append(join("\(base).\(ext)"))
        }
        return list
    }

    /// 校验单个候选文件：存在、够大、是音频容器、后缀与真实容器一致
    nonisolated static func validatedFile(at url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 2048 else { return nil }
        // 只做初筛（是音频容器、且 iOS 有解码器）。
        // 能不能真的播出声音，由下载时的 canDecode 与播放前的一次校验决定。
        guard let info = AudioFileInspector.inspect(url), info.playable else { return nil }
        // **后缀必须和真实容器一致**：AVFoundation 是按后缀挑 demuxer 的，
        // 一个装着 m4a 的 "xxx.mp3" 会被判成解码失败（-11800）。
        // 后缀不对就当没下过，让下载路径按真实容器重存一份。
        let diskExt = url.pathExtension.lowercased()
        if info.ext != diskExt, AudioFileInspector.supportedExtensions.contains(info.ext) {
            return nil
        }
        return url
    }

    nonisolated static func cachedFileURL(fileName: String) -> URL? {
        let relative = relativeName(fileName)
        for name in candidateNames(for: relative) {
            if let url = validatedFile(at: directory.appendingPathComponent(name)) { return url }
        }
        // 兼容旧版：以前所有文件都平铺在 Audio 根下。
        // 带目录的名字在目录里找不到时，再按纯文件名找一次 ——
        // 老用户的历史下载不搬家也照样能播。
        if relative.contains("/") {
            for name in candidateNames(for: (relative as NSString).lastPathComponent) {
                if let url = validatedFile(at: directory.appendingPathComponent(name)) { return url }
            }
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

    /// 把真实落盘名里的后缀换成嗅出来的容器后缀（不在支持列表里就保持原样）。
    /// **目录部分原样保留**，否则刚下到子目录里的文件会被搬到根目录去。
    nonisolated static func resolvedFileName(_ fileName: String, withExtension ext: String?) -> String {
        let relative = relativeName(fileName)
        let dir = (relative as NSString).deletingLastPathComponent
        let name = (relative as NSString).lastPathComponent
        var resolved = name
        if let ext, !ext.isEmpty,
           AudioFileInspector.supportedExtensions.contains(ext),
           (name as NSString).pathExtension.lowercased() != ext {
            let base = (name as NSString).deletingPathExtension
            if !base.isEmpty { resolved = "\(base).\(ext)" }
        }
        return dir.isEmpty || dir == "." ? resolved : "\(dir)/\(resolved)"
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
        let relative = Self.relativeName(fileName)
        var names = Self.candidateNames(for: relative)
        if relative.contains("/") {
            // 旧版平铺的那一份也一起删掉，不然"删了但还显示已下载"
            names += Self.candidateNames(for: (relative as NSString).lastPathComponent)
        }
        for name in names {
            try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent(name))
        }
        Self.pruneEmptyFolders(under: (relative as NSString).deletingLastPathComponent)
    }

    func progressValue(forFile fileName: String) -> Double? {
        progress[AudioCache.relativeName(fileName)]
    }

    func isDownloadingFile(_ fileName: String) -> Bool {
        downloading.contains(AudioCache.relativeName(fileName))
    }

    // MARK: - 下载

    /// 确保本地有这份音频；没有就下载。
    /// - Parameters:
    ///   - fileName: 相对 Documents/Audio 的路径（**可含网盘子目录**）——去重与进度都以它为 key，
    ///               所以同名但不同目录的两首不会互相顶掉。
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
        let name = Self.relativeName(fileName)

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

    // MARK: - 暂停 / 取消
    //
    // 下载是"一次请求一个文件"的长任务，用户随时可能想停一下。
    // 暂停会把已下好的部分留在系统的 resume data 里，继续时从断点接上；
    // 取消则是彻底放弃，进度归零、断点数据也丢掉。

    /// 暂停某一路下载（保留断点）
    func pauseDownload(_ fileName: String) {
        let name = Self.relativeName(fileName)
        guard let downloader = downloaders[name] else { return }
        downloader.pause()
    }

    /// 取消正在下载的一路（进度归零，不留断点）
    func cancelDownload(_ fileName: String) {
        let name = Self.relativeName(fileName)
        if let downloader = downloaders[name] {
            downloader.cancel()
        }
        resumeStore[name] = nil
        paused[name] = nil
        progress[name] = nil
    }

    /// 丢弃一条"已暂停"的记录（不下载了，也不要断点了）
    func discardPaused(_ fileName: String) {
        let name = Self.relativeName(fileName)
        resumeStore[name] = nil
        paused[name] = nil
        progress[name] = nil
    }

    /// 是否有一份可以续传的断点（上层决定「继续」按钮的文案时用）
    func hasResumeData(_ fileName: String) -> Bool {
        resumeStore[Self.relativeName(fileName)] != nil
    }

    private func performDownload(
        fileName: String,
        expectedSize: Int64,
        remoteURL: @escaping @MainActor () async throws -> URL
    ) async throws -> CachedAudio {
        try ensureDirectory()
        // 目标可能在网盘子目录里，先把它建出来
        try Self.ensureFolder(for: fileName)
        // 续传时先沿用暂停时的进度，条形不会从 62% 掉回 0 再涨上来
        progress[fileName] = paused[fileName] ?? 0
        downloading.insert(fileName)
        paused[fileName] = nil
        defer {
            downloading.remove(fileName)
            downloaders[fileName] = nil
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
                // 暂停过的那一路优先走断点续传
                try await runDownload(remote: remote, dest: staging, fileName: fileName,
                                      headers: headers, resumeData: resumeStore[fileName])
                resumeStore[fileName] = nil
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
                try? FileManager.default.removeItem(at: staging)
                // 暂停 / 取消是用户动作，不是"失败"：
                // 立刻退出，不去试第二个 header，也不把它报成下载错误。
                if let cacheError = error as? AudioCacheError, cacheError.isUserAction {
                    if cacheError == .paused {
                        // 进度被 defer 清掉之前先记下来，「下载中」要显示"停在 62%"
                        paused[fileName] = progress[fileName] ?? 0
                    } else {
                        resumeStore[fileName] = nil
                    }
                    throw cacheError
                }
                lastError = error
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
        headers: [String: String],
        resumeData: Data?
    ) async throws {
        // 下载器要在 continuation 外面拿得到，暂停时才收得回断点数据
        var box: FileDownloader?
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let downloader = FileDownloader(
                    remote: remote,
                    destination: dest,
                    headers: headers,
                    resumeData: resumeData,
                    onProgress: { [weak self] value in
                        Task { @MainActor in self?.notify(fileName, value) }
                    },
                    completion: { result in
                        continuation.resume(with: result)
                    }
                )
                box = downloader
                self.downloaders[fileName] = downloader
                downloader.start()
                // 保持引用到下载结束（否则会被提前释放）
                self.keepers.append(downloader)
            }
        } catch {
            // 暂停时把断点数据留给下一次 continue
            if let cacheError = error as? AudioCacheError, cacheError == .paused,
               let data = box?.resumeData {
                resumeStore[fileName] = data
            }
            throw error
        }
        keepers.removeAll { !$0.isRunning }
    }

    /// 正在下载的 downloader 强引用池
    private var keepers: [FileDownloader] = []
}

enum AudioCacheError: LocalizedError, Equatable {
    case invalidFile
    case notAudio
    case unsupportedFormat(String)
    case undecodable(format: String, detail: String)
    case truncated(got: Int64, expected: Int64)
    case http(Int)
    case cancelled
    /// 用户点了暂停。不是错误，调用方不该弹"下载失败"
    case paused

    /// 是不是用户主动停的（暂停 / 取消）
    var isUserAction: Bool {
        switch self {
        case .paused, .cancelled: return true
        default: return false
        }
    }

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
        case .paused: return "已暂停下载"
        }
    }
}

/// 单文件下载器：URLSessionDownloadDelegate。
///
/// 用系统的 download task 而不是自己拼 data task：系统负责落盘、重定向与断点，
/// 之前手写 data task 在跨域 302 时会丢 header，表现就是"一直下载超时"。
/// 另外在 `willPerformHTTPRedirection` 里把鉴权 header 重新注入到跳转请求上，
/// 这是百度 CDN 能真正下到文件的关键。
///
/// 暂停：`cancel(byProducingResumeData:)` 让系统把已下好的部分做成 resume data，
/// 继续时 `downloadTask(withResumeData:)` 从断点接上。
/// 百度 dlink 有时效性，续传请求可能被 403 —— 这时自动退回"从头下一次"，不会卡死。
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let remote: URL
    private let destination: URL
    private let headers: [String: String]
    private let initialResumeData: Data?
    private let onProgress: (Double) -> Void
    private let completion: (Result<Void, Error>) -> Void

    private var session: URLSession!
    private var task: URLSessionDownloadTask?
    private var finished = false
    private var statusCode = 0
    /// 这次中止是"用户按了暂停"（要留断点），而不是"取消"
    private var pausedIntent = false
    private var usedResumeData = false
    private var didRetryFresh = false

    /// 暂停时交给上层的断点数据（nil = 服务端不支持续传，只能从头来）
    private(set) var resumeData: Data?

    var isRunning: Bool { !finished }

    init(remote: URL,
         destination: URL,
         headers: [String: String],
         resumeData: Data? = nil,
         onProgress: @escaping (Double) -> Void,
         completion: @escaping (Result<Void, Error>) -> Void) {
        self.remote = remote
        self.destination = destination
        self.headers = headers
        self.initialResumeData = resumeData
        self.resumeData = resumeData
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
        if let data = initialResumeData, !data.isEmpty {
            usedResumeData = true
            let task = session.downloadTask(withResumeData: data)
            self.task = task
            task.resume()
            return
        }
        startFresh()
    }

    private func startFresh() {
        var request = URLRequest(url: remote)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.downloadTask(with: request)
        self.task = task
        task.resume()
    }

    /// 取消：彻底放弃，不留断点
    func cancel() {
        guard !finished else { return }
        pausedIntent = false
        task?.cancel()
        finish(.failure(AudioCacheError.cancelled))
    }

    /// 暂停：留断点，等 `finish` 之后由上层把 `resumeData` 存起来
    func pause() {
        guard !finished, let task else {
            finish(.failure(AudioCacheError.paused))
            return
        }
        pausedIntent = true
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self else { return }
            self.resumeData = data
            self.finish(.failure(AudioCacheError.paused))
        })
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard !finished, totalBytesExpectedToWrite > 0 else { return }
        // 续传时 totalBytesWritten 已经包含之前下好的部分，进度是连续的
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
            try Self.ensureParentDirectory(of: destination)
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
            // 用户按了暂停：等 `cancel(byProducingResumeData:)` 的回调来收尾，
            // 这里直接返回，否则会把"暂停"报成"取消"，断点就丢了。
            if (error as NSError).code == NSURLErrorCancelled {
                if pausedIntent { return }
                finish(.failure(AudioCacheError.cancelled))
                return
            }
            // 断点续传失败（dlink 过期 / 服务端不支持 Range）→ 从头再下一次
            if usedResumeData, !didRetryFresh {
                usedResumeData = false
                didRetryFresh = true
                resumeData = nil
                startFresh()
                return
            }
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

    private static func ensureParentDirectory(of url: URL) throws {
        let folder = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        session.invalidateAndCancel()
        completion(result)
    }
}
