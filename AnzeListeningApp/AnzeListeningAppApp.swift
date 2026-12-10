import SwiftUI
import SwiftData
import UIKit

@main
struct AnzeListeningAppApp: App {
    @StateObject private var appState = AppState()

    init() {
        // 原生 Tab 栏的未选中态默认是系统的「次级灰」（看起来发虚）。
        // 这里只改 **tint**，不碰背景/材质，液态玻璃外观原样保留；
        // 万一某个系统版本忽略这个设置，也只是回到系统默认，没有副作用。
        UITabBar.appearance().unselectedItemTintColor = UIColor { trait in
            UIColor(hex: trait.userInterfaceStyle == .dark ? "B9C4D0" : "2C3E50")
        }

        // 提前把播放页动效的 Metal 管线编译好（一次性，几十毫秒）。
        // 不预热的话，点进播放页的那一下会明显顿一拍。
        DispatchQueue.global(qos: .userInitiated).async {
            _ = DialPipeline.state
        }
    }

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            Track.self, Plan.self, PlanDay.self, EbbinghausItem.self,
            DailyPlan.self, Playlist.self, DailyTaskItem.self,
            PlaybackState.self, PlayEvent.self, Settings.self
        ])
        let config = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: false,
            allowsSave: true
        )
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            // 升级后极端情况下旧库无法轻量迁移：清掉本地库重建，保证 App 至少能启动
            print("⚠️ 数据容器创建失败，尝试重建：\(error)")
            Self.removeStoreFiles()
            if let retry = try? ModelContainer(for: schema, configurations: [config]) {
                return retry
            }
            let memory = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            if let fallback = try? ModelContainer(for: schema, configurations: [memory]) {
                return fallback
            }
            fatalError("无法创建数据容器：\(error)")
        }
    }()

    /// 删除 SwiftData 默认 store（仅迁移失败时调用）
    private static func removeStoreFiles() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        for name in ["default.store", "default.store-shm", "default.store-wal"] {
            let url = docs.appendingPathComponent(name)
            try? fm.removeItem(at: url)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .modelContainer(sharedModelContainer)
                .task {
                    // 首次启动写入默认设置
                    let context = sharedModelContainer.mainContext
                    let count = (try? context.fetchCount(FetchDescriptor<Settings>())) ?? 0
                    if count == 0 { context.insert(Settings()) }
                    appState.configure(context: context)
                }
        }
    }
}
