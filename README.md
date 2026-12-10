# 安泽听力宝 · iOS 源码项目

iPhone + iPad（Universal）原生 App，Swift 5 / SwiftUI / iOS 17+ / SwiftData。
纯本地架构 + 百度网盘 API，无后端、无推送、无第三方 SDK。

> **当前版本：`1.4.0`（Build 14）**
> 最近更新：2026-12-10 · 成就页整体重做（自绘卡通图标、本月累计听力、热力图日历、UI 改版）

> ⚠️ **重要**：源码在 Windows 上生成，无法在此环境编译。
> **没有 Mac 也能用**：本项目已内置 GitHub Actions 云编译工作流，产出未签名 IPA 后用免费 Apple ID 自签即可装到 iPhone/iPad。**完整步骤见 [`免Mac打包安装指南.html`](免Mac打包安装指南.html)**。有 Mac 则按本文「本地编译」一节操作。

---

## 一、当前版本功能

### 首页 · 学习日历
- 圆形头像（可在「我的」页点击更换，照片存在沙盒内，不上传）
- 学习日历卡：周视图 / 月视图切换、点选任意日期查看当天安排、打卡圆点标记（待听 / 已完成）
- 「我的听单」「我的计划」两个入口卡
- 当天任务分组卡：序号 + 标题 + 新学/复习标签 + 时长，点击任意一行直接播这一首
- 右上角**扁平化奖牌图标**（自绘，非 SF Symbol）→ 进入成就页

### 播放器
- 倍速不变调（0.6 / 0.8 / 1.0 / 1.2 / 1.5，家长门后可改）
- AB 复读、断点续播、后台与锁屏控制、睡眠定时
- 三种播放模式：单曲循环 / 顺序播放 / 随机播放；播完自动进下一首（看门狗兜底，不会停在结尾）
- 播放页频谱动效走 Metal 片元着色器 + 自建 CADisplayLink，SwiftUI 不参与每帧计算，120Hz 跟手不卡
- 冷启动自动恢复上次播放记录（只摆出记录，不自动出声）
- 底部系统 Tab 原生毛玻璃 + 折叠：随滚动自动收缩，全局生效（含二级页）

### 资源库 · 百度网盘
- 只读 `/apps/安泽听力宝/`，文件夹逐级导航
- 单文件下载 / **整文件夹一键下载**，下载中可**暂停、继续（断点续传）、取消**
- 本地文件按网盘目录结构归档，已下载列表按文件夹分组
- 工具栏：刷新 / 已下载 / 下载中 / 搜索 / 多选（最右）

### 熏听计划
- 手动编排（自动均分 / 指定第 N 天）与艾宾浩斯智能排期（第 1/2/4/7/15 天，可选第 30 天长期巩固）
- 「今天要听」支持**长按拖动排序**，顺序即播放顺序
- 未完成项次日顺延补听；计划可暂停、可结束规则（循环 / 停末天 / 进下一期）

### 每日限额（家长控制）
- 家长门（算术题）之后可设每日听力上限，默认 20 分钟
- 到额度后**所有起播入口一律拦下**（手动点击 / 锁屏播放 / 单曲重播 / AB 复读）并弹提示；暂停与拖进度条不拦

### 成就页（本版重做）
- 顶部渐变卡：**本月累计听力**（分钟 / 日均 / 环比上月）+ 连续天数、听过首数、本月打卡天数
- **热力图日历**：当月逐日按收听时长分 5 档着色，带图例与「最长一天」
- 近 7 天柱状图（今日高亮 + 数值标注）
- 成长徽章墙：连续打卡、累计时长、听过音频、复读次数、本月打卡、徽章收集，共 6 枚
- 听得最多的几首：名次 + 次数 + 进度条 + 最近收听日
- 全部图标为**自绘卡通矢量**（本色实心 + 白色内胆 + 深色细节），统一风格，不用 emoji

---

## 二、更新记录

### v1.4.0（2026-12-10）
- 首页右上角改为扁平化「成就」图标（自绘奖牌），语义与入口统一
- **修复点进成就页卡顿**：统计改为后台 `ModelContext` 取数 + 一次遍历按天聚合 + 结果缓存，主线程不再参与取数；`DateUtil` 去掉每次新建 `DateFormatter`（改日历分量拼键 + `dayIndex` 整数比较）
- 成就页新增「本月累计听力」与「热力图日历」
- 成就页 UI 重做：渐变头部卡 + 本月热力图 + 七日柱图 + 徽章墙 + 排行，统一分区标题与卡片规范
- 6 枚徽章图标全部重绘为统一风格卡通矢量，去掉 emoji

### v1.3.x（2026-12-09 ~ 12-10）
- 下载中的文件支持暂停 / 继续（断点续传）/ 取消
- 已下载文件按网盘文件夹分类；新增整文件夹下载
- 计划页「今天要听」支持长按拖动排序
- 每日限额改为硬拦截（所有起播入口），并补上提示弹窗
- 修复播放/暂停按钮状态反向（乐观态时序 + 兜底）
- 播放结束加看门狗：顺序/随机播完自动下一首、单曲循环自动重播
- 冷启动恢复上次播放记录；资源页新增「下载中」入口，多选移到最右

### v1.2.x（2026-12-09）
- 修复播放后全局卡死：`AppState` 不再转发 `audio.objectWillChange`（4Hz 音频进度导致全 App 每秒重算）
- 播放页动效改技术路径：Metal 片元着色器 + `CAMetalLayer`，离线 FFT 预烘焙
- 播放/暂停图标零残影（双字形常驻 + 关闭隐式动画）
- 全站取消背景插画，改纯白 / 纯黑（跟随系统深色）
- 首页与「我的」共用圆形头像，支持 PhotosPicker 上传

### v1.1.x（2026-12-09）
- 改用系统原生 Tab + 原生毛玻璃，去掉浅橙底；选中态主题橙、未选中黑
- 原生 Tab 折叠动效全局化（`tabBarMinimizeBehavior` + `tabViewBottomAccessory`）
- 家长门输入时键盘顶起 Tab 栏遮挡按钮的问题修复

### v1.0.0
- 首个可安装版本：百度授权、资源浏览、下载播放、每日听单、计划、家长门、统计

---

## 三、目录结构

```
AnzeListeningApp/
├── .github/workflows/
│   └── build-unsigned-ipa.yml       ← 云编译工作流（免 Mac 打包用）
├── AnzeListeningApp.xcodeproj/
│   └── xcshareddata/xcschemes/      ← 共享 scheme（命令行编译必需）
├── 免Mac打包安装指南.html            ← 无 Mac / 无付费账号时的完整操作手册
├── AnzeListeningApp/
│   ├── AnzeListeningAppApp.swift    ← App 入口 + ModelContainer
│   ├── AppState.swift               ← 全局状态，串联授权/网盘/播放器/计划/下载
│   ├── Models/Models.swift          ← 全部 SwiftData 模型
│   ├── DesignSystem/DesignSystem.swift  ← 色板/尺寸/防挤占组件/图标
│   ├── Services/
│   │   ├── Keychain.swift           ← token 存储
│   │   ├── BaiduAPI.swift           ← OAuth + 本地回调服务
│   │   ├── NetdiskService.swift     ← 列目录 / 下载 / 本地文件
│   │   ├── AudioCache.swift         ← 缓存目录映射 + 断点续传下载器
│   │   ├── AudioEngine.swift        ← 倍速不变调 / AB 复读 / 断点 / 后台 / 限额拦截
│   │   ├── SpectrumAnalyzer.swift   ← 离线 FFT（后台线程、可取消）
│   │   └── AvatarStore.swift        ← 头像读写
│   ├── Utilities/
│   │   ├── DateUtil.swift           ← 本地日历 / 日期键 / 日序号
│   │   └── PlanEngine.swift         ← 计划生成 / 艾宾浩斯排期
│   └── Views/
│       ├── ContentView.swift        ← 导航（iPhone TabView / iPad 分栏）+ 全局 toast
│       ├── HomeView.swift           ← 首页（头像 + 学习日历 + 今日任务）
│       ├── BottomDock.swift         ← 系统 Tab 附属槽里的播放条
│       ├── PlayerView.swift         ← 播放页
│       ├── DialMetal.swift          ← 播放页金属圆盘动效
│       ├── PlanView.swift           ← 计划页（含今天要听的长按排序）
│       ├── PlanEditView.swift       ← 计划编辑（自动/手动/艾宾浩斯）
│       ├── ResourceView.swift       ← 资源库（百度网盘 / 下载 / 多选）
│       ├── StatsView.swift          ← 成就页（本月听力 / 热力图 / 徽章墙）
│       ├── ProfileView.swift        ← 我的（头像 / 成就 / 设置）
│       └── SettingsView.swift       ← 家长门 + 设置
└── README.md
```

---

## 四、免 Mac 打包（无 Mac / 无付费账号）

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

## 五、本地编译（有 Mac）

### 1. 填百度网盘凭证

真实凭证放在 `AnzeListeningApp/Services/BaiduSecrets.swift`（仓库里是空占位符）：

```swift
enum BaiduSecrets {
    static let appKey = ""      // 字母数字混合
    static let appID  = ""      // 纯数字
    static let secretKey = ""
}
```

- **云端编译**：不用改文件，在仓库 Secrets 里配 `BAIDU_APP_KEY` / `BAIDU_APP_ID` / `BAIDU_SECRET_KEY`，编译时自动注入。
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

## 六、首次运行的授权链路

1. 首页 → 底部「资源」Tab → 点「未连接百度网盘」→「连接百度网盘」
2. 弹出百度授权页，点同意 → 自动跳回 App
3. 在应用详情 → 安全设置 → **「添加 OAuth 授权回调页地址」单独添加** `http://localhost:8080/callback`（只填全局框会报 `unknown client id`），保存后等 1–2 分钟生效

授权码流程用的是 App 内起的本地 HTTP 服务（`localhost:8080`）接回调，token 存 Keychain，过期自动刷新。

---

## 七、功能对照表

| 功能 | 位置 | 说明 |
|---|---|---|
| F01 百度授权 | BaiduAPI.swift | OAuth + 自动续期 |
| F02 资源浏览 | ResourceView.swift | 只列 `/apps/安泽听力宝/`，文件夹导航 |
| F03 播放器核心 | AudioEngine.swift | 倍速不变调、AB 复读、断点、后台/锁屏、睡眠定时 |
| F04 在线/下载 | NetdiskService + AudioCache | 单文件 / 整文件夹下载，暂停续传，按网盘目录归档 |
| F05 每日听单 | HomeView + PlanEngine | 首页一键开播，支持长按排序 |
| F06 时长控制 | AppState + SettingsView | 家长门后设上限，所有起播入口硬拦截 |
| F07 成就统计 | StatsView.swift | 本月累计、热力图日历、七日柱图、徽章墙、排行 |
| F08 家长门 + 极简 | SettingsView.swift | 算术题 7+8，孩子进不去 |
| F09 熏听计划 | PlanEditView.swift | 自动均分 / 手动指定第 N 天 / 拖拽排序 |
| F10 艾宾浩斯排期 | PlanEngine.buildEbbinghaus | 第 1/2/4/7/15 天复习（可选 30 天） |

---

## 八、实现约定（别踩的坑）

**图标**：功能性图标优先 SF Symbols（`IconSlot` / `BareIcon`，固定 `frame` + `.fixedSize()`）；
需要"设计感"的少量图标（首页成就奖牌、成就页徽章、播放/暂停字形）用 **`Canvas` + `Path` 自绘**，不打包任何图片资源。

**防挤占**：所有文字统一走 `FitText`（`lineLimit` + `minimumScaleFactor` + 尾部省略），数字 `monospacedDigit()`；
长内容页面一律 `ScrollView`；卡片圆角、描边、阴影统一走 `cardSurface()`。

**性能红线**：
- 不要在任何 `@Observable` / `ObservableObject` 里转发高频状态（播放进度 4Hz）。播放页之外的地方一律不订阅 `currentTime`。
- 统计类页面不要用 `@Query` 在主线程一次性取全表；用后台 `ModelContext` 取数 → 一次遍历聚合 → 缓存。
- 不要在 `body` 里做 `DateFormatter()` 这类对象分配，`DateUtil` 已提供零分配的 `key()` 与 `dayIndex()`。
- Metal 层必须 `allowsNextDrawableTimeout = true`，否则被遮挡时会阻塞主线程。

---

## 九、TestFlight 分发

1. App Store Connect 建 App 记录（Bundle ID 与 Xcode 一致）
2. Xcode → Product → Archive → Distribute App → App Store Connect → Upload
3. **用内部测试员**（≤100 人，App Store Connect 用户）首个构建无需 Beta 审核
4. 每个构建 90 天到期，设 60 天提醒重传

---

## 十、已知限制 / 待验证

- 百度 `download` 接口返回跳转链接，本项目**默认走"下载到本地再播"**（更稳），在线播放未做。
- 睡眠定时用 `Task.sleep`，App 被系统杀掉后计时不保；家用场景可接受。
- 本项目未在真机编译验证（生成环境无 Xcode）。首次编译如有 SDK 微调报错，按 Xcode 提示修正即可。
- 倍速选项、每日上限默认 20 分钟，均可在家长门后修改。
- 成就页统计以「自然日」为粒度，跨零点收听会算到当天；不足 1 分钟不计入热力图档位。
