import SwiftUI

/// 圆形头像：首页左上角与「我的」页共用这一个组件，尺寸不同、外观完全一致。
///
/// 没有设置过头像时用「渐变圆 + 小熊」，和原来首页封面那套配色一脉相承；
/// 设置过就画上传的图片（等比填充 + 圆形裁切）。
struct AvatarView: View {
    @ObservedObject var store: AvatarStore
    var size: CGFloat = 56

    var body: some View {
        ZStack {
            if let image = store.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Circle()
                    .fill(LinearGradient(colors: [Palette.sunLight, Palette.mintLight],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("🐻")
                    .font(.system(size: size * 0.48))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        // 两道细边：一道白色高光（贴在毛玻璃/白底上都能立住），一道极淡描边
        .overlay(Circle().strokeBorder(Color.white.opacity(0.85),
                                       lineWidth: max(1, size * 0.035)))
        .overlay(Circle().strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: Palette.shadow.opacity(0.10), radius: size * 0.12, x: 0, y: size * 0.05)
        .contentShape(Circle())
        .accessibilityHidden(true)
    }
}
