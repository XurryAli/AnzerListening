import SwiftUI
import SwiftData

/// 兼容旧入口：实际使用新的计划向导。
struct PlanEditView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        PlanWizardView(editing: app.allPlans().first).environmentObject(app)
    }
}
