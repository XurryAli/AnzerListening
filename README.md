# 安泽听力宝 · iOS 源码项目

iPhone + iPad（Universal）原生 App，Swift 5.9 / SwiftUI / iOS 17+ / SwiftData。
纯本地架构 + 百度网盘 API，无后端、无推送、无第三方 SDK。

> ⚠️ **重要**：源码在 Windows 上生成，无法在此环境编译。
> **没有 Mac 也能用**：本项目已内置 GitHub Actions 云编译工作流，产出未签名 IPA 后用免费 Apple ID 自签即可装到 iPhone/iPad。**完整步骤见 [`免Mac打包安装指南.html`](免Mac打包安装指南.html)**。有 Mac 则按本文第二节本地编译。

---

## 一、目录结构

```
AnzeListeningApp/
├── .github/workflows/
│   └── build-unsigned-ipa.yml       ← 云编译工作流（免 Mac 打包用）
├── AnzeListeningApp.xcodeproj/
│   └── xcshareddata/xcschemes/      ← 共享 scheme（命令行编译必需）
├── 免Mac打包安装指南.html            ← 无 Mac / 无付费账号时的完整操作手册
├── AnzeListeningApp/
│   ├── AnzeListeningAppApp.swift    ← App 入口 + ModelContainer
│   ├── AppState.swift               ← 全局状态，串联授权/网盘/播放器/计划
│   ├── Models/Models.swift          ← 全部 SwiftData 模型
│   ├── DesignSystem/DesignSystem.swift  ← 色板/尺寸/防挤占组件
│   ├── Services/
│   │   ├── Keychain.swift           ← token 存储
│   │   ├── BaiduAPI.swift           ← OAuth + 本地回调服务
│   │   ├── NetdiskService.swift     ← 列目录 / 下载 / 本地文件
│   │   └── AudioEngine.swift        ← 倍速不变调 / AB 复读 / 断点 / 后台
│   ├── Utilities/
│   │   ├── DateUtil.swift           ← 本地日历 / 日期键
│   │   └── PlanEngine.swift         ← 计划生成 / 艾宾浩斯排期
│   └── Views/
│       ├── ContentView.swift        ← 导航（iPhone TabView / iPad 分栏）
│       ├── HomeView.swift           ← 首页（大播放键）
│       ├── PlayerView.swift         ← 播放页
│       ├── PlanView.swift           ← 计划页（只读 + 复习时间轴）
│       ├── PlanEditView.swift       ← 计划编辑（自动/手动/艾宾浩斯）
│       ├── ResourceView.swift       ← 资源库（百度网盘）
│       ├── StatsView.swift          ← 统计
│       └── SettingsView.swift       ← 家长门 + 设置
└── README.md
```

---

## 一·B、免 Mac 打包（无 Mac / 无付费账号）

完整图文步骤见 [`免Mac打包安装指南.html`](免Mac打包安装指南.html)。摘要：

1. 在 GitHub 仓库加 3 个 Secret：`BAIDU_APP_KEY` / `BAIDU_APP_ID` / `BAIDU_SECRET_KEY`；
2. 把整个项目传到 GitHub 仓库（**可以是公开仓库**，凭证不会进代码）；
3. 推送后 `.github/workflows/build-unsigned-ipa.yml` 自动在云端编译，约 3–8 分钟；
4. 在 Actions 页面下载 `AnzeListeningApp-unsigned-IPA` 产物，解压得 `.ipa`；
5. Windows 上用 **AltStore**（可 Wi-Fi 自动续签）或 **Sideloadly** 填免费 Apple ID 自签安装；
6. 手机 设置 → 通用 → VPN 与设备管理 → 信任开发者。

限制：免费签名 **7 天到期需重签**（数据不丢）、最多 3 台设备；本项目不依赖付费能力，功能完整。
编译失败时把 Actions 日志里的红色报错发我，我改代码后重新推送即可出新包。

### 凭证怎么存（重要）

真实凭证**不写在代码里**，放在 `AnzeListeningApp/Services/BaiduSecrets.swift`，
该文件在仓库中只有空占位符，编译前由 Actions 用仓库 Secrets 覆盖写入。

- 加 Secret：仓库 → **Settings → Secrets and variables → Actions → New repository secret**
  | Name | 值 |
  |---|---|
  | `BAIDU_APP_KEY` | AppKey（字母数字混合） |
  | `BAIDU_APP_ID` | AppID（纯数字） |
  | `BAIDU_SECRET_KEY` | SecretKey |
- 没加 Secret 也能编译成功，但装上后资源页会提示「未配置百度网盘凭证」。
- CI 有一道防泄漏检查：一旦发现提交版本里带非空凭证，**编译直接失败**，避免手滑把密钥推上去。
- 本地用 Xcode 编译时，可临时把真实值填进 `BaiduSecrets.swift`，但**不要 commit / push**。

### 为什么建议公开仓库

私有仓库的 GitHub Actions 按分钟计费，**macOS runner 是 10 倍费率**，
Free 账号每月 2000 分钟额度只够跑约 200 分钟真实构建，用完任务会**永久停在
"Waiting for a runner to pick up this job"**。公开仓库用标准 runner 完全免费、不限时长。

> ⚠️ 本仓库历史提交里曾包含真实凭证。改成公开前请先到百度网盘开放平台**重置 SecretKey**，
> 旧密钥作废后历史里的值即失效。

---

## 二、编译前必做的 3 件事

### 1. 填百度网盘凭证

真实凭证放在 `AnzeListeningApp/Services/BaiduSecrets.swift`（仓库里是空占位符）：

```swift
enum BaiduSecrets {
    static let appKey = ""      // 字母数字混合
    static let appID  = ""      // 纯数字
    static let secretKey = ""
}
```

- **云端编译**：不用改文件，在仓库 Secrets 里配 `BAIDU_APP_KEY` / `BAIDU_APP_ID` / `BAIDU_SECRET_KEY`，编译时自动注入（见上文「凭证怎么存」）。
- **本地 Xcode 编译**：临时填进上面的空字符串，**不要提交**。

> 目录名 `/apps/安泽听力宝/` 由应用名称决定，别改应用名。

### 2. 配置签名 + Bundle ID

- Xcode 打开 `AnzeListeningApp.xcodeproj`
- 选 Target → Signing & Capabilities → Team 选你的 Apple 个人开发者账号
- Bundle ID 已设为 `com.anze.listening`（如与 App Store Connect 里建的不一致，改成一致的）
- 确认 **Background Modes → Audio** 已勾选（project.pbxproj 里已写入 `UIBackgroundModes = audio`）

### 3. 设置应用图标（可选）

项目用了 `ASSETCATALOG_COMPILER_APPICON_NAME`，但没打包图标资源。
在 Xcode 里新建 `Assets.xcassets → AppIcon.appiconset`，或删除 build setting 里的对应项。不设也能跑，只是用默认图标。

---

## 三、首次运行的授权链路

1. 首页 → 底部「资源」Tab → 点「未连接百度网盘」→「连接百度网盘」
2. 弹出百度授权页，点同意 → 自动跳回 App
3. 在应用详情 → 安全设置 → **「添加 OAuth 授权回调页地址」单独添加** `http://localhost:8080/callback`（只填全局框会报 `unknown client id`），保存后等 1–2 分钟生效

授权码流程用的是 App 内起的本地 HTTP 服务（`localhost:8080`）接回调，token 存 Keychain，过期自动刷新。

---

## 四、功能对照（已实现 P0 全部）

| 功能 | 位置 | 说明 |
|---|---|---|
| F01 百度授权 | BaiduAPI.swift | OAuth + 自动续期 |
| F02 资源浏览 | ResourceView.swift | 只列 `/apps/安泽听力宝/`，文件夹导航 |
| F03 播放器核心 | AudioEngine.swift | 倍速不变调、AB 复读、断点、后台/锁屏、睡眠定时 |
| F04 在线/下载 | NetdiskService.swift | 默认下载本地，离线可播 |
| F05 每日听单 | HomeView + PlanEngine | 首页一键开播 |
| F06 时长控制 | AppState + SettingsView | 家长门后设上限，到点停 |
| F07 听力汇总 | StatsView.swift | 今日时长、连续天数、7 日柱状图、徽章 |
| F08 家长门 + 极简 | SettingsView.swift | 算术题 7+8，孩子进不去 |
| F09 熏听计划（含手动加音频） | PlanEditView.swift | 自动均分 / 手动指定第 N 天 / 拖拽排序 |
| F10 艾宾浩斯排期 | PlanEngine.buildEbbinghaus | 第 1/2/4/7/15 天复习（可选 30 天），到期日一次性落库 |

---

## 五、关于「不挤占 + 扁平图标」的实现约定

这两个要求在代码里是**系统性保证**的，不是逐个页面临时处理：

**图标**：全部用 **SF Symbols**（`Image(systemName:)`），系统内置矢量、天然扁平、零图片资源打包。所有图标统一走 `IconSlot` / `BareIcon` 组件，固定 `frame` + `.fixedSize()`，不会被相邻文字挤压变形。

**防挤占**：所有文字统一走 `FitText` 组件，带 `lineLimit` + `minimumScaleFactor` + 尾部省略；数字用 `monospacedDigit()` 防跳动；长内容页面一律 `ScrollView` 包裹；卡片间距用 `Metrics` 常量统一。这样任何长度的文字都不会撑破布局。

---

## 六、TestFlight 分发

1. App Store Connect 建 App 记录（Bundle ID 与 Xcode 一致）
2. Xcode → Product → Archive → Distribute App → App Store Connect → Upload
3. **用内部测试员**（≤100 人，App Store Connect 用户）首个构建无需 Beta 审核
4. 每个构建 90 天到期，设 60 天提醒重传

---

## 七、已知限制 / 待验证

- 百度 `download` 接口返回跳转链接，本项目**默认走"下载到本地再播"**（更稳），在线播放未做。
- 睡眠定时用 `Task.sleep`，App 被系统杀掉后计时不保；家用场景可接受。
- 本项目未在真机编译验证（生成环境无 Xcode）。首次编译如有 SDK 微调报错，按 Xcode 提示修正即可；SwiftData `#Predicate` 在个别 beta SDK 上语法略有差异。
- 倍速选项、每日上限默认 20 分钟，均可在家长门后修改。
