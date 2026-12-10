import UIKit
import Combine

/// 孩子头像：一张存在沙盒里的图片，首页与「我的」共用同一份。
///
/// 为什么单独做一个存储而不是塞进 SwiftData：
/// 头像是「一张原图 + 若干缩略尺寸」，二进制约几百 KB，放进数据库会拖慢每次
/// 读取（首页每次重算 body 都不想碰它）。写进 Documents/Profile/avatar.jpg，
/// 只留一个内存里的 `UIImage` 给视图用，读写都便宜。
final class AvatarStore: ObservableObject {
    static let shared = AvatarStore()

    /// 落盘前的最长边：够 3x 屏上的 66pt 头像，又不至于把几十 MB 的原图存进沙盒
    private static let maxSide: CGFloat = 512

    @Published private(set) var image: UIImage?

    private let folder: URL
    private var fileURL: URL { folder.appendingPathComponent("avatar.jpg") }

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        folder = docs.appendingPathComponent("Profile", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("avatar.jpg")
        image = Self.decode(contentsOf: url)
    }

    /// 存一张新头像。返回 false = 这张图读不出来（相册里的 HEIC 偶尔会这样）
    @discardableResult
    func setImage(data: Data) -> Bool {
        guard let decoded = UIImage(data: data) else { return false }
        let normalized = Self.downscale(decoded, maxSide: Self.maxSide)
        guard let jpeg = normalized.jpegData(compressionQuality: 0.9) else { return false }
        do {
            try jpeg.write(to: fileURL, options: .atomic)
        } catch {
            return false
        }
        image = normalized
        return true
    }

    func reset() {
        try? FileManager.default.removeItem(at: fileURL)
        image = nil
    }

    // MARK: - 图像处理

    private static func decode(contentsOf url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    /// 等比缩到最长边 `maxSide`；本来就是小图就原样返回，不放大
    private static func downscale(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let side = max(image.size.width, image.size.height)
        guard side > maxSide, side > 0 else { return image }
        let ratio = maxSide / side
        let target = CGSize(width: (image.size.width * ratio).rounded(),
                            height: (image.size.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
