import Foundation
import UIKit
import OSLog

// MARK: - 统一的网络会话
//
// 背景：`URLSession.shared` 的 `waitsForConnectivity` 是 **false**，
// 一旦此刻网络栈认为"不可用"就**立刻**抛 -1009
// （NSURLErrorNotConnectedToInternet），不会等网络恢复。
//
// 本 App 有一个典型触发场景：系统授权页（ASWebAuthenticationSession）
// 被 `cancel()` 收起的**同一瞬间**就去换 token —— 此时 App 刚从 Safari 切回来，
// 还处于 inactive，网络栈会直接判离线，于是家长就看到
// "换取 token 失败：网络请求失败：The Internet connection appears to be offline."，
// 而实际上网完全正常。
//
// 所以这里做了三件事：
// 1. `waitsForConnectivity = true`：网络短暂不可用时**等待**而不是立刻失败；
// 2. 发请求前等 App 真正回到 active（而不是刚被 cancel 掉授权页的那一刻）；
// 3. 对 -1009 / -1001 / -1005 等瞬时错误做退避重试。

enum NetworkSession {
    private static let logger = Logger(subsystem: "com.anze.listening", category: "network")

    /// 业务请求用的会话（短请求：换 token、列目录、取下载链接）。
    static let shared: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true          // 关键：别在网络抖动时立刻失败
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// 这些错误是"瞬时的"：等一下就好，不该直接把失败甩给家长。
    static func isTransient(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        switch ns.code {
        case NSURLErrorNotConnectedToInternet,   // -1009 被判离线（最常见的误判）
             NSURLErrorNetworkConnectionLost,    // -1005 连接被重置
             NSURLErrorTimedOut,                 // -1001 超时
             NSURLErrorCannotConnectToHost,      // -1004
             NSURLErrorDNSLookupFailed,          // -1006
             NSURLErrorInternationalRoamingOff,
             NSURLErrorDataNotAllowed:
            return true
        default:
            return false
        }
    }

    /// 等 App 回到前台且处于 active。
    ///
    /// 授权页刚刚 `cancel()` 时 App 可能还是 inactive，这时候发请求会被判离线。
    /// 最多等 `timeout` 秒，超时也照常发（网络层自己有 waitsForConnectivity 兜着）。
    @MainActor
    static func waitUntilActive(timeout: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        while UIApplication.shared.applicationState != .active, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// 带退避重试的请求。只对**瞬时**错误重试，业务错误（4xx 解析出的 error）不重试。
    static func data(
        for request: URLRequest,
        attempts: Int = 3,
        session: URLSession = NetworkSession.shared
    ) async throws -> (Data, URLResponse) {
        var lastError: Error?
        for attempt in 0..<max(1, attempts) {
            do {
                return try await session.data(for: request)
            } catch {
                lastError = error
                let transient = isTransient(error)
                logger.error("请求失败（第 \(attempt + 1) 次）transient=\(transient, privacy: .public) \(error.localizedDescription, privacy: .public)")
                guard transient, attempt < attempts - 1 else { break }
                // 0.5s → 1.2s → 2.5s 退避，给网络栈恢复的时间
                let delay = [0.5, 1.2, 2.5][min(attempt, 2)]
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    /// 把网络错误翻译成家长能看懂的话。
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch ns.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed:
            return "手机当前没有联网（请检查 Wi-Fi 或蜂窝数据）"
        case NSURLErrorTimedOut:
            return "网络超时，请检查网络后重试"
        case NSURLErrorNetworkConnectionLost:
            return "网络连接中断，请重试"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return "域名解析失败，请检查网络（可能是 DNS 问题）"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted:
            return "安全连接失败，请检查系统时间是否正确"
        default:
            return "网络请求失败：\(error.localizedDescription)"
        }
    }
}
