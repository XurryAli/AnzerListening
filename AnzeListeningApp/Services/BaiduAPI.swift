import Foundation
import AuthenticationServices
import OSLog
import UIKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - 配置
//
// 真实凭证放在 `BaiduSecrets.swift`（仓库里只有空占位符），
// 云端编译时由 GitHub Actions 从仓库 Secrets 注入。这里只做转发。

enum BaiduConfig {
    /// 应用详情里的 AppKey（字母数字混合）——OAuth 的 client_id
    static var appKey: String { BaiduSecrets.appKey }
    /// 纯数字的 AppID —— OAuth 的 device_id
    static var appID: String { BaiduSecrets.appID }
    /// SecretKey —— 换 token 用
    static var secretKey: String { BaiduSecrets.secretKey }
    /// 资源根目录（目录名由应用名决定，应用名别改）
    static let rootPath = "/apps/安泽听力宝"
    /// 本地回调（需在应用详情→安全设置→添加 OAuth 授权回调页地址 单独登记）
    static let redirectURI = "http://localhost:8080/callback"
    static let callbackHost = "localhost"
    static let callbackPort: UInt16 = 8080

    /// 凭证是否已注入。仓库里的占位符为空 → false，资源页会提示去配置。
    static var isConfigured: Bool {
        !BaiduSecrets.appKey.isEmpty
            && !BaiduSecrets.appID.isEmpty
            && !BaiduSecrets.secretKey.isEmpty
    }
}

// MARK: - OAuth 错误

enum BaiduAuthError: LocalizedError {
    case notConfigured
    case noCode
    case stateMismatch
    case tokenFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "未配置百度网盘凭证（AppKey / AppID / SecretKey）"
        case .noCode: return "授权回调里没有拿到 code"
        case .stateMismatch: return "授权校验失败（state 不匹配）"
        case .tokenFailed(let m): return "换取 token 失败：\(m)"
        case .cancelled: return "已取消授权"
        }
    }
}

// MARK: - 授权服务

@MainActor
final class BaiduAuth: NSObject, ObservableObject {
    @Published var isAuthorized = false
    @Published var message = ""

    private var authSession: ASWebAuthenticationSession?
    private var callbackListener: LocalCallbackListener?
    private var expectedState = ""
    /// 系统授权页是否已被关闭（用户手动点了 X）
    private var authSessionDismissed = false
    /// 系统授权页回调里直接带回来的 code（部分 iOS 版本会走这里）
    private var pendingCode: String?
    private let logger = Logger(subsystem: "com.anze.listening", category: "auth")

    override init() {
        super.init()
        isAuthorized = Keychain.hasToken
    }

    /// 发起授权。
    ///
    /// 关键：**不能依赖 `ASWebAuthenticationSession` 的 completion**。
    /// 回调地址是 `http://localhost:8080/callback`，iOS 不把它当自定义 scheme，
    /// 而是直接加载网页（家长看到"✓ 授权完成"页）。此时 completion 只有在
    /// 家长**手动关掉那个页面**时才会触发 —— 不关就一直挂着，
    /// 表现为"授权成功了但 App 还显示未连接"。
    ///
    /// 所以这里改成：起本地监听 → 开系统授权页 → **轮询监听拿 code**，
    /// 一拿到就继续换 token，并主动收起授权页。
    func authorize(presentationAnchor: ASPresentationAnchor) async throws {
        // 凭证没注入（仓库占位符为空）就直接拦下，别去撞百度接口
        guard BaiduConfig.isConfigured else { throw BaiduAuthError.notConfigured }

        // 防止上次失败残留的监听占用端口，导致本次授权收不到回调
        callbackListener?.stop()
        callbackListener = nil
        expectedState = UUID().uuidString
        authSessionDismissed = false
        pendingCode = nil

        let listener = LocalCallbackListener(port: BaiduConfig.callbackPort)
        listener.start()
        callbackListener = listener

        var components = URLComponents(string: "https://openapi.baidu.com/oauth/2.0/authorize")!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: BaiduConfig.appKey),   // 注意：AppKey，不是 AppID
            URLQueryItem(name: "redirect_uri", value: BaiduConfig.redirectURI),
            URLQueryItem(name: "scope", value: "basic,netdisk"),
            URLQueryItem(name: "device_id", value: BaiduConfig.appID),    // 纯数字 AppID
            URLQueryItem(name: "state", value: expectedState),
            URLQueryItem(name: "display", value: "mobile"),
            URLQueryItem(name: "force_login", value: "0")
        ]
        guard let url = components.url else {
            listener.stop(); callbackListener = nil
            throw BaiduAuthError.noCode
        }

        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "http") { [weak self] callbackURL, _ in
            Task { @MainActor in
                guard let self else { return }
                self.authSessionDismissed = true
                if let callbackURL,
                   let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
                   let c = items.first(where: { $0.name == "code" })?.value, !c.isEmpty {
                    self.pendingCode = c
                }
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        session.start()

        let code: String
        do {
            code = try await waitForCode(listener: listener)
        } catch {
            authSession?.cancel(); authSession = nil
            listener.stop(); callbackListener = nil
            throw error
        }

        // 先把授权页收起、关掉本地监听，再换 token
        authSession?.cancel()
        authSession = nil
        listener.stop()
        callbackListener = nil

        // 等 App 真正回到前台再发网络请求。
        // 授权页是 Safari 进程，它关掉的一瞬间 App 还是 inactive，
        // 这时候发请求会被网络栈判成"离线"（-1009），
        // 表现出来就是"网络请求失败：The Internet connection appears to be offline"。
        await NetworkSession.waitUntilActive(timeout: 4)
        // 再给网络栈一点恢复时间（Safari 退出后路由/代理配置可能刚刷新）
        try? await Task.sleep(nanoseconds: 300_000_000)

        try await exchangeCodeForToken(code)
        isAuthorized = true
        message = "百度网盘已连接"
        logger.info("授权成功")
    }

    /// 轮询等待 code。授权页被关掉且确实没收到回调时才判定为取消。
    private func waitForCode(listener: LocalCallbackListener) async throws -> String {
        let deadline = Date().addingTimeInterval(180)
        var dismissedAt: Date?

        while Date() < deadline {
            if let c = pendingCode, !c.isEmpty { return c }
            if let c = listener.lastCode, !c.isEmpty { return c }

            // 授权页已关闭：再给本地监听 2 秒补收（关闭和回调几乎同时发生）
            if authSessionDismissed {
                if dismissedAt == nil { dismissedAt = Date() }
                if Date().timeIntervalSince(dismissedAt!) > 2 { throw BaiduAuthError.cancelled }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        throw BaiduAuthError.noCode
    }

    /// 用 code 换 token；并负责过期前刷新。
    func exchangeCodeForToken(_ code: String) async throws {
        let token = try await postToken(params: [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": BaiduConfig.appKey,
            "client_secret": BaiduConfig.secretKey,
            "redirect_uri": BaiduConfig.redirectURI
        ])
        try saveToken(token)
    }

    /// 确保 token 有效；过期则用 refresh_token 续期。
    func ensureValidToken() async throws -> String {
        if !Keychain.isExpired, let t = Keychain.string(for: .accessToken) { return t }
        guard let refresh = Keychain.string(for: .refreshToken) else {
            isAuthorized = false
            throw BaiduAuthError.tokenFailed("需要重新授权")
        }
        let token = try await postToken(params: [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": BaiduConfig.appKey,
            "client_secret": BaiduConfig.secretKey
        ])
        try saveToken(token)
        return token.access_token ?? ""
    }

    func disconnect() {
        Keychain.deleteAll()
        isAuthorized = false
        message = "已断开百度网盘"
    }

    /// 重新读取 Keychain 校正连接状态。
    /// 授权成功后调用一次，避免"授权成功但页面还是未连接"。
    func refreshState() {
        let has = Keychain.hasToken
        if isAuthorized != has { isAuthorized = has }
    }

    /// 表单编码：所有值都做百分号转义。
    ///
    /// 之前只转义了 code / redirect_uri，`client_secret` 是原样拼进 body 的 ——
    /// 一旦 SecretKey 含 `+`、`/`、`=`、`&` 之一，body 就废了，百度的响应会是
    /// 一个看不懂的 400。这里统一按 `application/x-www-form-urlencoded` 规范编码。
    private static func formEncode(_ params: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return params
            .sorted { $0.key < $1.key }
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
    }

    /// 请求 token 接口。
    ///
    /// 关键：**必须保留 HTTP 状态码和响应体**。之前这里直接 `guard statusCode == 200
    /// else { throw "HTTP 错误" }`，把百度的真实原因（凭证错 / code 失效 / 回调地址不符）
    /// 全丢了，家长只能看到一句"HTTP 错误"，无从排查。
    private func postToken(params: [String: String]) async throws -> TokenResponse {
        // 授权页刚被 cancel() 收起时 App 可能还是 inactive，此刻发请求会被判离线（-1009）。
        // 先等回到前台，再用带重试的会话发出去。
        await NetworkSession.waitUntilActive()

        var request = URLRequest(url: URL(string: "https://openapi.baidu.com/oauth/2.0/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.formEncode(params).utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await NetworkSession.data(for: request, attempts: 3)
        } catch {
            throw BaiduAuthError.tokenFailed(NetworkSession.describe(error))
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        let raw = String(data: data, encoding: .utf8) ?? ""

        // 无论状态码多少都先尝试解析：百度习惯用 200 + error 字段报错，
        // 也常用 400/401 配合 error_description。
        let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)
        if let err = decoded?.error, !err.isEmpty {
            let desc = decoded?.error_description ?? ""
            logger.error("token 接口报错 status=\(status) error=\(err, privacy: .public) desc=\(desc, privacy: .public)")
            throw BaiduAuthError.tokenFailed(Self.explain(error: err, description: desc, status: status))
        }

        guard status == 200 else {
            logger.error("token 接口 HTTP \(status) body=\(raw.prefix(300), privacy: .public)")
            // 响应体可能是整页 HTML，截断后再进提示，避免弹窗被撑爆
            let brief = raw.isEmpty ? "" : String(raw.prefix(120))
            throw BaiduAuthError.tokenFailed(Self.explain(error: "", description: brief, status: status))
        }

        guard let decoded, let access = decoded.access_token, !access.isEmpty else {
            logger.error("token 响应缺少 access_token body=\(raw.prefix(300), privacy: .public)")
            throw BaiduAuthError.tokenFailed("接口没有返回 access_token（HTTP \(status)）")
        }
        return decoded
    }

    /// 把百度的错误码/状态码翻译成家长能看懂、且知道下一步该做什么的话。
    private static func explain(error: String, description: String, status: Int) -> String {
        let detail = description.isEmpty ? "" : "（\(description)）"
        switch error {
        case "invalid_client", "unknown_client_id":
            return "AppKey 或 SecretKey 不正确\(detail)。请确认 GitHub Secrets 里的 BAIDU_APP_KEY / BAIDU_SECRET_KEY 与百度开放平台一致"
        case "invalid_grant":
            return "授权码已失效或已被使用\(detail)。请重新点一次「连接百度网盘」"
        case "invalid_request":
            return "请求参数不完整\(detail)"
        case "unauthorized_client":
            return "这个应用没有该授权范围\(detail)。请检查百度开放平台里应用的权限设置"
        case "expired_token", "invalid_token":
            return "登录已过期\(detail)，请重新连接百度网盘"
        case "redirect_uri_mismatch":
            return "回调地址与百度开放平台登记的不一致\(detail)。请在应用详情→安全设置里登记 \(BaiduConfig.redirectURI)"
        default:
            if status == 401 || status == 403 {
                return "凭证校验未通过（HTTP \(status)）\(detail)。请核对 GitHub Secrets 里的百度凭证"
            }
            if status >= 500 {
                return "百度服务器开小差了（HTTP \(status)），请稍后重试"
            }
            if error.isEmpty {
                return "HTTP \(status)\(detail)"
            }
            return "\(error)（HTTP \(status)）\(detail)"
        }
    }

    private func saveToken(_ token: TokenResponse) throws {
        guard let access = token.access_token, !access.isEmpty else {
            throw BaiduAuthError.tokenFailed("接口没有返回 access_token")
        }
        Keychain.set(access, for: .accessToken)
        // refresh_token 有时不返回（refresh 场景下百度可能只给新的 access_token），保留旧值
        if let refresh = token.refresh_token, !refresh.isEmpty {
            Keychain.set(refresh, for: .refreshToken)
        }
        let expiresIn = token.expires_in ?? 2592000   // 缺省按 30 天
        let expiry = Date().timeIntervalSince1970 + Double(expiresIn)
        Keychain.set(String(expiry), for: .expiresAt)
    }
}

extension BaiduAuth: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // iOS 15+：从活跃 scene 里取 keyWindow（isKeyWindow 已废弃，改用 windowScene.keyWindow）
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene,
               let window = windowScene.keyWindow {
                return window
            }
        }
        return ASPresentationAnchor()
    }
}

private struct TokenResponse: Decodable {
    let access_token: String?
    let refresh_token: String?
    let expires_in: Int?
    let error: String?
    let error_description: String?
}

// MARK: - 本地回调监听（App 内起 HTTP 服务接 code）

private final class LocalCallbackListener {
    private var server: HTTPServer?
    private let port: UInt16
    private(set) var lastState: String?
    private(set) var lastCode: String?

    init(port: UInt16) { self.port = port }

    func start() {
        server = HTTPServer(port: port)
        server?.onRequest = { [weak self] url in
            if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
                self?.lastState = items.first(where: { $0.name == "state" })?.value
                self?.lastCode = items.first(where: { $0.name == "code" })?.value
            }
            return """
            <html><body style="font-family:-apple-system;text-align:center;padding-top:60px">
            <h2>✓ 授权完成</h2><p>可以回到「安泽听力宝」了</p></body></html>
            """
        }
        server?.start()
    }

    func stop() { server?.stop(); server = nil }
}

/// 极简 HTTPServer，基于 POSIX socket（不依赖任何第三方库、占用极小）。
private final class HTTPServer {
    private var socketFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    let port: UInt16
    var onRequest: ((URL) -> String)?

    init(port: UInt16) { self.port = port }

    func start() {
        socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = in_port_t(port.bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                bind(socketFD, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { close(socketFD); socketFD = -1; return }
        listen(socketFD, 5)
        startAcceptLoop()
    }

    private func startAcceptLoop() {
        acceptSource = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: .global())
        acceptSource?.setEventHandler { [weak self] in
            guard let self, self.socketFD >= 0 else { return }
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                    accept(self.socketFD, sockaddrPtr, &len)
                }
            }
            guard clientFD >= 0 else { return }
            self.handle(clientFD: clientFD)
        }
        acceptSource?.resume()
    }

    private func handle(clientFD: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = recv(clientFD, &buffer, buffer.count, 0)
        guard n > 0 else { close(clientFD); return }
        let request = String(decoding: buffer[0..<n], as: UTF8.self)
        let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
        var callbackURL: URL?
        if let pathComponent = firstLine.split(separator: " ").dropFirst().first {
            callbackURL = URL(string: "http://localhost\(pathComponent)")
        }
        let html = onRequest?(callbackURL ?? URL(string: "http://localhost/")!) ?? "OK"
        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
        _ = response.withCString { send(clientFD, $0, strlen($0), 0) }
        close(clientFD)
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        if socketFD >= 0 { close(socketFD); socketFD = -1 }
    }

    deinit { stop() }
}
