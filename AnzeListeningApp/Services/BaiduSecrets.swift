import Foundation

// MARK: - 百度网盘凭证（敏感）
//
// ⚠️ 仓库里只保留**空占位符**，真实值绝不入库。
//
// 【云端编译】GitHub Actions 会在编译前用仓库 Secrets 覆盖写入本文件：
//   BAIDU_APP_KEY     → AppKey（字母数字混合，OAuth 的 client_id）
//   BAIDU_APP_ID      → AppID（纯数字，OAuth 的 device_id）
//   BAIDU_SECRET_KEY  → SecretKey（换 token 用）
// 注入逻辑见 .github/workflows/build-unsigned-ipa.yml 的「注入百度凭证」一步。
//
// 【本地用 Xcode 编译】把下面三个空字符串临时改成真实值即可，
// 但**改完不要 commit / push**（会泄漏凭证）。CI 里有一道检查：
// 一旦发现提交版本里带真实凭证，编译直接失败。

// 保持为空时 App 仍能编译运行，资源页会提示「未配置百度凭证」。

enum BaiduSecrets {
    static let appKey = ""
    static let appID = ""
    static let secretKey = ""
}
