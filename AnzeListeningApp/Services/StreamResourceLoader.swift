import Foundation
import AVFoundation
import OSLog
import ObjectiveC

/// 通过自定义 scheme + AVAssetResourceLoaderDelegate，给 AVPlayer 的网络请求注入
/// 百度 dlink 必需的 User-Agent / Referer，实现真正的边下边播。
///
/// 关键点（之前「点了播放没声音」的根因）：
/// 1. 代理队列必须是**串行队列**——苹果要求 resource loader 的 delegate queue 串行，
///    之前用 global() 并发队列会让回调乱序，AVPlayer 一直等不到数据。
/// 2. AVPlayer 请求整个文件时 `requestsAllDataToEndOfResource == true`，
///    此时不能发 `bytes=0-<巨大数字>`，否则百度返回 416，播放静默失败。
final class StreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate {

    static let scheme = "anzestream"

    private let realURL: URL
    private let headers: [String: String]
    private var tasks: [AVAssetResourceLoadingRequest: URLSessionDataTask] = [:]
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.anze.listening", category: "stream")
    /// 串行回调队列（苹果硬性要求）
    let queue = DispatchQueue(label: "com.anze.listening.stream.loader")

    init(url: URL, headers: [String: String]) {
        self.realURL = url
        self.headers = headers
    }

    /// 生成一个走本 loader 的 AVURLAsset
    static func asset(realURL: URL, headers: [String: String]) -> AVURLAsset {
        let rawName = realURL.lastPathComponent as NSString
        let ext = rawName.pathExtension
        let safeName = ext.isEmpty ? "audio" : "audio.\(ext)"
        let placeholder = URL(string: "\(scheme)://host/\(safeName)")
            ?? URL(string: "\(scheme)://host/audio")!
        let asset = AVURLAsset(url: placeholder)
        let loader = StreamResourceLoader(url: realURL, headers: headers)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        objc_setAssociatedObject(asset, &AssociatedKeys.loader, loader, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return asset
    }

    private enum AssociatedKeys {
        static var loader: UInt8 = 0
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let scheme = loadingRequest.request.url?.scheme, scheme == StreamResourceLoader.scheme else {
            return false
        }

        var request = URLRequest(url: realURL)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.timeoutInterval = 30

        // 透传 Range：AVPlayer 分段请求，必须支持 206 才能拖动与快速起播
        if let dataRequest = loadingRequest.dataRequest {
            let start = dataRequest.requestedOffset
            if dataRequest.requestsAllDataToEndOfResource {
                request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range")
            } else {
                let length = Int64(dataRequest.requestedLength)
                if length > 0 {
                    let end = start + length - 1
                    request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                }
            }
        }

        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            // 统一切回串行队列处理 loadingRequest
            self.queue.async {
                if loadingRequest.isCancelled || loadingRequest.isFinished {
                    self.removeTask(for: loadingRequest)
                    return
                }

                if let error {
                    self.logger.error("流式请求失败：\(error.localizedDescription)")
                    loadingRequest.finishLoading(with: error)
                    self.removeTask(for: loadingRequest)
                    return
                }

                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? -1
                guard (200...299).contains(status) else {
                    let err = NSError(domain: "StreamPlayer", code: status,
                                      userInfo: [NSLocalizedDescriptionKey: "音频 HTTP \(status)"])
                    loadingRequest.finishLoading(with: err)
                    self.removeTask(for: loadingRequest)
                    return
                }

                // 先填元信息，再回数据
                if let info = loadingRequest.contentInformationRequest {
                    info.isByteRangeAccessSupported = true
                    var total = http?.expectedContentLength ?? -1
                    if let contentRange = http?.allHeaderFields["Content-Range"] as? String,
                       let last = contentRange.split(separator: "/").last {
                        total = Int64(last) ?? total
                    }
                    if total > 0 { info.contentLength = total }
                    let mime = http?.allHeaderFields["Content-Type"] as? String ?? ""
                    info.contentType = Self.uti(for: mime, fallbackURL: self.realURL)
                }

                if let data, !data.isEmpty {
                    loadingRequest.dataRequest?.respond(with: data)
                }
                loadingRequest.finishLoading()
                self.removeTask(for: loadingRequest)
            }
        }

        lock.lock()
        tasks[loadingRequest] = task
        lock.unlock()
        task.resume()
        return true
    }

    // 注意：新版 SDK 方法名已从 didCancelLoadingRequest 改为 didCancel
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        removeTask(for: loadingRequest, cancel: true)
    }

    private func removeTask(for loadingRequest: AVAssetResourceLoadingRequest, cancel: Bool = false) {
        lock.lock()
        if let task = tasks.removeValue(forKey: loadingRequest), cancel { task.cancel() }
        lock.unlock()
    }

    /// 扩展名 / MIME → UTI（直接用字符串，避免依赖 AVFileType 中并不存在的常量）
    private static func uti(for mime: String, fallbackURL: URL) -> String {
        switch fallbackURL.pathExtension.lowercased() {
        case "m4a", "m4b", "aac", "mp4": return "public.mpeg-4-audio"
        case "wav": return "com.microsoft.waveform-audio"
        case "flac": return "org.xiph.flac"
        case "aiff", "aif": return "public.aiff-audio"
        case "caf": return "com.apple.coreaudio-format"
        default: return "public.mp3"
        }
    }
}
