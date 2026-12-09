import SwiftUI
import SwiftData

@main
struct AnzeListeningAppApp: App {
    @StateObject private var appState = AppState()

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
            fatalError("无法创建数据容器：\(error)")
        }
    }()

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
