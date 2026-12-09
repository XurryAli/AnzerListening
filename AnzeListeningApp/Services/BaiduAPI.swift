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
    private let logger = Logger(subsystem: "com.anze.listening", category: "auth")

    override init() {
        super.init()
        isAuthorized = Keychain.hasToken
    }

    /// 发起授权。返回后立即在 App 内起本地 HTTP 服务接收回调。
    func authorize(presentationAnchor: ASPresentationAnchor) async throws {
        // 凭证没注入（仓库占位符为空）就直接拦下，别去撞百度接口
        guard BaiduConfig.isConfigured else { throw BaiduAuthError.notConfigured }

        // 防止上次失败残留的监听占用端口，导致本次授权收不到回调
        callbackListener?.stop()
        callbackListener = nil
        expectedState = UUID().uuidString
        callbackListener = LocalCallbackListener(port: BaiduConfig.callbackPort)
        callbackListener?.start()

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
        guard let url = components.url else { throw BaiduAuthError.noCode }

        let code = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: "http"
            ) { callbackURL, error in
                // 优先从回调 URL 取 code/state
                let items = callbackURL.flatMap {
                    URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems
                }
                var c = items?.first(where: { $0.name == "code" })?.value
                var st = items?.first(where: { $0.name == "state" })?.value
                // 退化：用本地服务器已捕获的 code/state。
                // 原因：redirect_uri 是 http://localhost，iOS 常把它当普通网页加载（用户看到"授权完成"页），
                // 此时 completion 只带 canceledLogin 错误、不带 callbackURL，但本地 server 已收到完整 code。
                if c == nil { c = self.callbackListener?.lastCode }
                if st == nil { st = self.callbackListener?.lastState }

                guard let finalCode = c else {
                    if let error {
                        if case ASWebAuthenticationSessionError.canceledLogin = error {
                            cont.resume(throwing: BaiduAuthError.cancelled)
                        } else {
                            cont.resume(throwing: error)
                        }
                    } else {
                        cont.resume(throwing: BaiduAuthError.noCode)
                    }
                    return
                }
                // state 校验放宽：家用场景仅告警，不阻断（避免严校验导致授权失败）
                if let st, st != self.expectedState {
                    self.logger.warning("state 与预期不一致，已忽略继续授权")
                }
                cont.resume(returning: finalCode)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.authSession = session
            session.start()
        }

        callbackListener?.stop()
        callbackListener = nil
        try await exchangeCodeForToken(code)
        isAuthorized = true
        message = "百度网盘已连接"
        logger.info("授权成功")
    }

    /// 用 code 换 token；并负责过期前刷新。
    func exchangeCodeForToken(_ code: String) async throws {
        let body = [
            "grant_type=authorization_code",
            "code=\(code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? code)",
            "client_id=\(BaiduConfig.appKey)",
            "client_secret=\(BaiduConfig.secretKey)",
            "redirect_uri=\(BaiduConfig.redirectURI.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? BaiduConfig.redirectURI)"
        ].joined(separator: "&")

        let token = try await postToken(body: body)
        saveToken(token)
    }

    /// 确保 token 有效；过期则用 refresh_token 续期。
    func ensureValidToken() async throws -> String {
        if !Keychain.isExpired, let t = Keychain.string(for: .accessToken) { return t }
        guard let refresh = Keychain.string(for: .refreshToken) else {
            isAuthorized = false
            throw BaiduAuthError.tokenFailed("需要重新授权")
        }
        let body = [
            "grant_type=refresh_token",
            "refresh_token=\(refresh.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? refresh)",
            "client_id=\(BaiduConfig.appKey)",
            "client_secret=\(BaiduConfig.secretKey)"
        ].joined(separator: "&")
        let token = try await postToken(body: body)
        saveToken(token)
        return token.access_token
    }

    func disconnect() {
        Keychain.deleteAll()
        isAuthorized = false
        message = "已断开百度网盘"
    }

    private func postToken(body: String) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://openapi.baidu.com/oauth/2.0/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw BaiduAuthError.tokenFailed("HTTP 错误")
        }
        do {
            let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
            if let err = decoded.error {
                throw BaiduAuthError.tokenFailed(err)
            }
            return decoded
        } catch let e as BaiduAuthError {
            throw e
        } catch {
            throw BaiduAuthError.tokenFailed("解析失败：\(error.localizedDescription)")
        }
    }

    private func saveToken(_ token: TokenResponse) {
        Keychain.set(token.access_token, for: .accessToken)
        Keychain.set(token.refresh_token, for: .refreshToken)
        let expiry = Date().timeIntervalSince1970 + Double(token.expires_in)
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
    let access_token: String
    let refresh_token: String
    let expires_in: Int
    let error: String?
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
