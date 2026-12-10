import SwiftUI

// MARK: - 全 App 统一底色
//
// 上一版是一张「绘本插画」背景（天空渐变 + 太阳/月亮 + 云 + 三层山丘 + 星点）。
// 现在全部去掉：家长反馈插画太抢眼，正文读起来累，换页时明暗还会跳一下。
//
// 现在只有一个纯色底：浅色 **纯白**、深色 **纯黑**，随系统外观自动切换
// （`Palette.appBg` 是动态色，系统切深色时重绘一次就到底，不需要在每个页面里判断）。
//
// 为什么保留 `.appBackdrop()` 这个入口而不是把调用点删掉：
//   1. 十个页面都只写一行 `.appBackdrop()`，以后想再换底色只改这一处；
//   2. 它是一个 `.background`，不占布局、不吃 safe area 判定，删改都不会影响页面结构。

extension View {
    /// 全 App 共用底色。所有页面根视图都调用它，保证换页时底色不跳变。
    func appBackdrop() -> some View {
        background(Palette.appBg.ignoresSafeArea())
    }
}
