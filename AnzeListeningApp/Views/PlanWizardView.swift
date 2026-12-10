import SwiftUI
import SwiftData

/// 计划向导：创建计划 → 选音乐 → 手动编排 / 艾宾浩斯 → 完成
struct PlanWizardView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query private var plans: [Plan]
    @Query private var planDays: [PlanDay]
    @Query private var existingItems: [EbbinghausItem]
    @Query private var allTracks: [Track]

    var editingID: UUID?

    @State private var step = 1
    @State private var planName = "我的熏听计划"
    @State private var mode: PlanMode = .ebbinghaus
    @State private var totalDays = 14
    @State private var useDay30 = false
    @State private var newPerDay = 3
    @State private var startDate = DateUtil.startOfDay(Date())
    /// 有序保存选中的音频，保证「每天新学」的分批顺序稳定
    @State private var chosen: [UUID] = []
    @State private var dayAssignments: [Int: [UUID]] = [:]
    @State private var selectedDay = 1
    @State private var showTrackPicker = false
    @State private var showDayPicker = false
    /// 用户是否在第三步手工改过分配。
    /// 改过之后就不能再"按天数自动重排"，否则他刚加进第 5 天的那首会被下一次重排冲掉。
    @State private var customized = false
    @State private var saved = false
    @State private var loaded = false

    /// 只有已下载的音频才能进计划
    private var downloadedTracks: [Track] {
        allTracks.filter { track in
            AudioCache.hasCached(fileName: track.localFileName)
        }
    }

    private var isEditing: Bool { editingID != nil }

    var body: some View {
            VStack(spacing: 0) {
                stepIndicator
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        switch step {
                        case 1: stepOneBasics
                        case 2: stepTwoMusic
                        default: stepThreeArrange
                        }
                    }
                    .padding(18)
                    .padding(.bottom, 90)
                }
                bottomBar
            }
            .appBackdrop()
            .navigationTitle(isEditing ? "编辑计划" : "创建计划")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showTrackPicker) { trackPickerSheet }
            .sheet(isPresented: $showDayPicker) { dayTrackPickerSheet }
            .onAppear {
                if !loaded { loaded = true; loadExisting() }
            }
            .onChange(of: totalDays) { _, _ in
                if mode == .manual && !customized { dayAssignments = distributed() }
            }
            .onChange(of: chosen) { _, _ in
                if mode == .manual && !customized { dayAssignments = distributed() }
            }
            .alert("已完成", isPresented: $saved) {
                Button("好") { dismiss() }
            } message: {
                Text("计划已保存，今天的内容会自动出现在首页")
            }
    }

    // MARK: 步骤指示

    private var stepIndicator: some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { s in
                VStack(spacing: 3) {
                    Capsule().fill(s <= step ? Palette.primary : Palette.line).frame(height: 5)
                    FitText(text: ["基本信息", "选择音乐", "编排方式"][s - 1],
                            font: .system(size: 10, weight: s == step ? .bold : .regular),
                            color: s <= step ? Palette.primary : Palette.textSub, lines: 1, alignment: .center)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    // MARK: 步骤1：基本信息

    private var stepOneBasics: some View {
        VStack(alignment: .leading, spacing: 14) {
            FitText(text: "第一步 · 计划基本信息", font: .system(size: 18, weight: .heavy), lines: 1)
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    field(label: "计划名称") {
                        TextField("计划名称", text: $planName)
                            .font(.system(size: 14, weight: .semibold))
                            .textFieldStyle(.roundedBorder)
                    }
                    field(label: "起始日期") {
                        DatePicker("", selection: $startDate, displayedComponents: .date)
                            .datePickerStyle(.compact)
                            .labelsHidden()
                    }
                    field(label: "编排方式") {
                        HStack(spacing: 8) {
                            ForEach(PlanMode.allCases) { m in
                                Button { mode = m } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: m == .manual ? "hand.draw.fill" : "brain.head.profile")
                                            .font(.system(size: 17))
                                        FitText(text: m.displayName, font: .system(size: 12, weight: .bold),
                                                lines: 1, alignment: .center)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 66)
                                    .background(mode == m ? Palette.primaryLight : Palette.appBg)
                                    .foregroundStyle(mode == m ? Palette.primaryDark : Palette.textSub)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(mode == m ? Palette.primary : Palette.line, lineWidth: 1.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    FitText(text: mode == .manual
                            ? "手动编排：把音频按顺序分到每一天，可以逐天调整。"
                            : "艾宾浩斯：每天学一组新音频，之后在第 2、3、5、8、16（可选 31）天自动安排复习。",
                            font: .system(size: 12), color: Palette.textSub, lines: 3)
                }
            }
        }
    }

    // MARK: 步骤2：选音乐

    private var stepTwoMusic: some View {
        VStack(alignment: .leading, spacing: 14) {
            FitText(text: "第二步 · 选择音乐", font: .system(size: 18, weight: .heavy), lines: 1)
            FitText(text: "按播放顺序选择，艾宾浩斯会按顺序每天新学一组",
                    font: .system(size: 12), color: Palette.textSub, lines: 2)
            Button { showTrackPicker = true } label: {
                HStack {
                    Image(systemName: "plus.circle.fill").font(.system(size: 16))
                    FitText(text: "添加音频", font: .system(size: 14, weight: .bold), lines: 1)
                    Spacer()
                    FitText(text: "已选 \(chosen.count) 首", font: .system(size: 12), color: Palette.textSub, lines: 1)
                }
                .foregroundStyle(Palette.primary)
                .padding(14)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            if chosen.isEmpty {
                FitText(text: "还没有选音乐，点上方「添加音频」",
                        font: .system(size: 13), color: Palette.textSub, lines: 1)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(chosen.enumerated()), id: \.element) { index, tid in
                        HStack(spacing: 8) {
                            FitText(text: "\(index + 1)", font: .system(size: 11, weight: .bold),
                                    color: Palette.textSub, lines: 1, alignment: .center)
                                .frame(width: 20)
                            FitText(text: trackTitle(tid), font: .system(size: 13, weight: .semibold), lines: 1)
                            Spacer(minLength: 4)
                            Button { removeChosen(tid) } label: {
                                Image(systemName: "minus.circle.fill").font(.system(size: 18))
                                    .foregroundStyle(Palette.primary.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        if index != chosen.count - 1 { Divider().background(Palette.line).padding(.leading, 40) }
                    }
                }
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: 步骤3：编排

    private var stepThreeArrange: some View {
        VStack(alignment: .leading, spacing: 14) {
            if mode == .manual { manualArrange } else { ebbinghausArrange }
        }
    }

    // MARK: 艾宾浩斯

    private var ebbinghausArrange: some View {
        VStack(alignment: .leading, spacing: 14) {
            FitText(text: "第三步 · 艾宾浩斯自动编排", font: .system(size: 18, weight: .heavy), lines: 1)

            Card {
                VStack(alignment: .leading, spacing: 14) {
                    // 慢刷 / 快刷：对应每天新学数量
                    HStack(spacing: 6) {
                        paceButton(title: "慢刷", sub: "每天 2 首", value: 2)
                        paceButton(title: "快刷", sub: "每天 5 首", value: 5)
                    }

                    Toggle(isOn: $useDay30) {
                        VStack(alignment: .leading, spacing: 2) {
                            FitText(text: "第 30 天再巩固一次", font: .system(size: 13, weight: .semibold), lines: 1)
                            FitText(text: "开启后复习 6 次：第 2、3、5、8、16、31 天",
                                    font: .system(size: 11), color: Palette.textSub, lines: 1)
                        }
                    }
                    .tint(Palette.purple)

                    Stepper(value: $newPerDay, in: 1...10) {
                        HStack {
                            FitText(text: "每天新学", font: .system(size: 14, weight: .semibold), lines: 1)
                            Spacer()
                            FitText(text: "\(newPerDay) 首", font: .system(size: 14, weight: .bold),
                                    color: Palette.primary, lines: 1, monospaced: true)
                        }
                    }

                    HStack(spacing: 6) {
                        ForEach(reviewOffsets, id: \.self) { offset in
                            FitText(text: "第\(offset + 1)天", font: .system(size: 10, weight: .bold),
                                    color: Palette.mintDark, lines: 1, alignment: .center)
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(Palette.mintLight)
                                .clipShape(Capsule())
                        }
                    }

                    Divider().background(Palette.line)

                    HStack {
                        FitText(text: "按现在的设置", font: .system(size: 12), color: Palette.textSub, lines: 1)
                        Spacer()
                        FitText(text: "共 \(previewTotalDays) 天 · \(chosen.count) 首",
                                font: .system(size: 12, weight: .bold), color: Palette.primary, lines: 1)
                    }
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        FitText(text: "每日安排预览", font: .system(size: 13, weight: .bold), lines: 1)
                        Spacer()
                        FitText(text: "新学 + 复习", font: .system(size: 11), color: Palette.textSub, lines: 1)
                    }
                    .padding(.bottom, 8)

                    ForEach(previewRows, id: \.day) { row in
                        HStack(spacing: 8) {
                            FitText(text: "第\(row.day)天", font: .system(size: 12, weight: .heavy), lines: 1)
                                .frame(width: 52, alignment: .leading)
                            if row.newCount > 0 {
                                badge("新学 \(row.newCount)", Palette.mintDark, Palette.mintLight)
                            }
                            if row.reviewCount > 0 {
                                badge("复习 \(row.reviewCount)", Palette.sky, Palette.skyLight)
                            }
                            Spacer(minLength: 0)
                            FitText(text: "\(row.newCount + row.reviewCount) 项",
                                    font: .system(size: 11), color: Palette.textSub, lines: 1)
                        }
                        .padding(.vertical, 6)
                        if row.day != previewRows.last?.day {
                            Divider().background(Palette.line)
                        }
                    }
                    if previewDays.count > 10 {
                        FitText(text: "后面还有 \(previewDays.count - 10) 天，保存后可在计划页展开查看",
                                font: .system(size: 11), color: Palette.textSub, lines: 2)
                            .padding(.top, 8)
                    }
                }
            }
        }
    }

    private var reviewOffsets: [Int] {
        useDay30 ? [1, 2, 4, 7, 15, 30] : [1, 2, 4, 7, 15]
    }

    private func paceButton(title: String, sub: String, value: Int) -> some View {
        let active = newPerDay == value
        return Button { newPerDay = value } label: {
            VStack(spacing: 2) {
                FitText(text: title, font: .system(size: 13, weight: .bold),
                        color: active ? Palette.primaryDark : Palette.textSub, lines: 1, alignment: .center)
                FitText(text: sub, font: .system(size: 10),
                        color: active ? Palette.primaryDark.opacity(0.8) : Palette.textSub, lines: 1, alignment: .center)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(active ? Palette.primaryLight : Palette.appBg)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(active ? Palette.primary : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    private var previewTotalDays: Int {
        PlanEngine.ebbinghausTotalDays(trackCount: chosen.count, newPerDay: newPerDay, useDay30: useDay30)
    }

    private struct PreviewRow {
        let day: Int
        let newCount: Int
        let reviewCount: Int
    }

    private var previewRows: [PreviewRow] { Array(previewDays.prefix(10)) }

    private var previewDays: [PreviewRow] {
        guard !chosen.isEmpty else { return [] }
        let per = max(newPerDay, 1)
        var newCounts: [Int: Int] = [:]
        var reviewCounts: [Int: Int] = [:]
        for (idx, _) in chosen.enumerated() {
            let batch = idx / per
            newCounts[batch + 1, default: 0] += 1
            for offset in reviewOffsets {
                reviewCounts[batch + 1 + offset, default: 0] += 1
            }
        }
        let days = Array(newCounts.keys) + Array(reviewCounts.keys)
        guard let maxDay = days.max() else { return [] }
        return (1...maxDay).compactMap { day in
            let n = newCounts[day] ?? 0
            let r = reviewCounts[day] ?? 0
            guard n + r > 0 else { return nil }
            return PreviewRow(day: day, newCount: n, reviewCount: r)
        }
    }

    // MARK: 手动编排

    private var manualArrange: some View {
        VStack(alignment: .leading, spacing: 14) {
            FitText(text: "第三步 · 手动编排", font: .system(size: 18, weight: .heavy), lines: 1)
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Stepper(value: $totalDays, in: 1...120) {
                        HStack {
                            FitText(text: "计划天数", font: .system(size: 14, weight: .semibold), lines: 1)
                            Spacer()
                            FitText(text: "\(totalDays) 天", font: .system(size: 14, weight: .bold),
                                    color: Palette.primary, lines: 1, monospaced: true)
                        }
                    }
                    FitText(text: "先把音频按顺序均分到每天，再点某一天单独添加或移除。",
                            font: .system(size: 12), color: Palette.textSub, lines: 2)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    FitText(text: "按天查看 / 调整", font: .system(size: 13, weight: .bold), lines: 1)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(1...totalDays, id: \.self) { day in
                                Button { selectedDay = day; ensureAssignment(for: day) } label: {
                                    VStack(spacing: 2) {
                                        FitText(text: "\(day)", font: .system(size: 14, weight: .heavy),
                                                color: selectedDay == day ? Palette.primaryDark : Palette.text,
                                                lines: 1, alignment: .center)
                                        FitText(text: "\(dayAssignments[day]?.count ?? 0)",
                                                font: .system(size: 9), color: Palette.textSub,
                                                lines: 1, alignment: .center)
                                    }
                                    .frame(width: 44, height: 50)
                                    .background(selectedDay == day ? Palette.primaryLight : Palette.appBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Divider().background(Palette.line)

                    // 当天的小标题 + 「添加」入口
                    // 旧版这里只有每行一个删除键，完全没有"往这天加一首"的地方 —— 这就是问题 5。
                    HStack(spacing: 8) {
                        FitText(text: "第 \(selectedDay) 天 · \(dayCount(selectedDay)) 首",
                                font: .system(size: 12, weight: .semibold), color: Palette.textSub, lines: 1)
                        Spacer(minLength: 4)
                        Button { showDayPicker = true } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .bold))
                                FitText(text: "添加", font: .system(size: 12, weight: .bold), lines: 1)
                            }
                            .foregroundStyle(Palette.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Palette.primaryLight)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("向第 \(selectedDay) 天添加音频")
                    }

                    if dayCount(selectedDay) == 0 {
                        FitText(text: "这一天还没有音频，点右上「添加」",
                                font: .system(size: 12), color: Palette.textSub, lines: 1)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    } else {
                        ForEach(dayAssignments[selectedDay] ?? [], id: \.self) { tid in
                            HStack(spacing: 8) {
                                FitText(text: trackTitle(tid), font: .system(size: 12, weight: .semibold), lines: 1)
                                Spacer(minLength: 4)
                                Button {
                                    removeFromDay(tid, day: selectedDay)
                                } label: {
                                    Image(systemName: "minus.circle.fill").font(.system(size: 16))
                                        .foregroundStyle(Palette.primary.opacity(0.85))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("从第 \(selectedDay) 天移除")
                            }
                            .padding(.vertical, 5)
                        }
                    }
                }
            }

            // 还没排进任何一天的音频：直接点 + 就能加到当前选中日
            if !unassigned.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        FitText(text: "未编排 · \(unassigned.count) 首",
                                font: .system(size: 13, weight: .bold), lines: 1)
                        FitText(text: "点后面的 + 加到第 \(selectedDay) 天",
                                font: .system(size: 11), color: Palette.textSub, lines: 1)
                        ForEach(unassigned, id: \.self) { tid in
                            HStack(spacing: 8) {
                                FitText(text: trackTitle(tid), font: .system(size: 12, weight: .semibold), lines: 1)
                                Spacer(minLength: 4)
                                Button { addToDay(tid, day: selectedDay) } label: {
                                    Image(systemName: "plus.circle.fill").font(.system(size: 17))
                                        .foregroundStyle(Palette.primary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("把 \(trackTitle(tid)) 加到第 \(selectedDay) 天")
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
    }

    /// 已排进某一天的音频 id
    private var assignedIDs: Set<UUID> {
        Set(dayAssignments.values.flatMap { $0 })
    }

    /// 选了但还没排进任何一天
    private var unassigned: [UUID] {
        let assigned = assignedIDs
        return chosen.filter { !assigned.contains($0) }
    }

    private func dayCount(_ day: Int) -> Int { dayAssignments[day]?.count ?? 0 }

    private func addToDay(_ id: UUID, day: Int) {
        var list = dayAssignments[day] ?? []
        guard !list.contains(id) else { return }
        list.append(id)
        dayAssignments[day] = list
        customized = true
        if !chosen.contains(id) {
            chosen.append(id)   // 允许把"第二步没选"的音频直接塞进某天
        }
    }

    /// 只是从这一天移除，音频回到「未编排」池子，不会从计划里消失
    private func removeFromDay(_ id: UUID, day: Int) {
        dayAssignments[day]?.removeAll { $0 == id }
        customized = true
    }

    // MARK: 某天加音频的选择器

    private var dayTrackPickerSheet: some View {
        NavigationStack {
            List {
                if downloadedTracks.isEmpty {
                    FitText(text: "还没有已下载的音频，先去资源页下载吧",
                            font: .system(size: 13), color: Palette.textSub, lines: 2)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    Section {
                        ForEach(downloadedTracks) { track in
                            let on = (dayAssignments[selectedDay] ?? []).contains(track.id)
                            Button { toggleInDay(track.id) } label: {
                                HStack(spacing: 12) {
                                    IconSlot(symbol: "waveform",
                                             foreground: on ? .white : Palette.sky,
                                             background: on ? Palette.primary : Palette.skyLight,
                                             size: 16, slot: 38)
                                    VStack(alignment: .leading, spacing: 3) {
                                        FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                        FitText(text: track.album ?? "音频", font: .system(size: 11),
                                                color: Palette.textSub, lines: 1)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 22))
                                        .foregroundStyle(on ? Palette.primary : Palette.line)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(on ? Palette.primaryLight.opacity(0.45) : Color.clear)
                        }
                    } header: {
                        FitText(text: "勾选要放进第 \(selectedDay) 天的音频",
                                font: .system(size: 12), color: Palette.textSub, lines: 1)
                    }
                }
            }
            .navigationTitle("第 \(selectedDay) 天")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成（\(dayCount(selectedDay))）") { showDayPicker = false }
                        .fontWeight(.bold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggleInDay(_ id: UUID) {
        let exists = (dayAssignments[selectedDay] ?? []).contains(id)
        if exists {
            removeFromDay(id, day: selectedDay)
        } else {
            addToDay(id, day: selectedDay)
        }
    }

    // MARK: 底部按钮

    private var bottomBar: some View {
        VStack {
            Divider()
            HStack(spacing: 12) {
                if step > 1 {
                    Button { step -= 1 } label: {
                        FitText(text: "上一步", font: .system(size: 14, weight: .bold), color: Palette.textSub,
                                lines: 1, alignment: .center)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Palette.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    if step < 3 { step += 1 } else { save() }
                } label: {
                    FitText(text: step < 3 ? "下一步" : "完成",
                            font: .system(size: 14, weight: .bold), color: .white, lines: 1, alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(canAdvance ? Palette.primary : Palette.textSub)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canAdvance)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Palette.appBg)
        }
    }

    private var canAdvance: Bool {
        switch step {
        case 1: return !planName.trimmingCharacters(in: .whitespaces).isEmpty
        case 2: return !chosen.isEmpty
        default: return true
        }
    }

    // MARK: 选音频

    private var trackPickerSheet: some View {
        NavigationStack {
            List {
                if downloadedTracks.isEmpty {
                    FitText(text: "还没有已下载的音频，先去资源页下载吧",
                            font: .system(size: 13), color: Palette.textSub, lines: 2)
                        .frame(maxWidth: .infinity, minHeight: 100)
                } else {
                    ForEach(downloadedTracks) { track in
                        let on = chosen.contains(track.id)
                        Button { toggleChosen(track.id) } label: {
                            HStack(spacing: 12) {
                                IconSlot(symbol: "waveform",
                                         foreground: on ? .white : Palette.sky,
                                         background: on ? Palette.primary : Palette.skyLight,
                                         size: 16, slot: 38)
                                VStack(alignment: .leading, spacing: 3) {
                                    FitText(text: track.title, font: .system(size: 14, weight: .semibold), lines: 1)
                                    FitText(text: track.album ?? "音频", font: .system(size: 11),
                                            color: Palette.textSub, lines: 1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22))
                                    .foregroundStyle(on ? Palette.primary : Palette.line)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(on ? Palette.primaryLight.opacity(0.45) : Color.clear)
                    }
                }
            }
            .navigationTitle("选择音频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(chosen.count == downloadedTracks.count && !downloadedTracks.isEmpty ? "清空" : "全选") {
                        if chosen.count == downloadedTracks.count {
                            chosen.removeAll()
                        } else {
                            chosen = downloadedTracks.map { $0.id }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成（\(chosen.count)）") {
                        showTrackPicker = false
                        if mode == .manual { ensureAllAssignments() }
                    }
                    .fontWeight(.bold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: 辅助

    private func trackTitle(_ id: UUID) -> String {
        allTracks.first(where: { $0.id == id })?.title ?? "音频"
    }

    private func toggleChosen(_ id: UUID) {
        if let idx = chosen.firstIndex(of: id) {
            chosen.remove(at: idx)
        } else {
            chosen.append(id)
        }
        if mode == .manual { ensureAllAssignments() }
    }

    private func removeChosen(_ id: UUID) {
        chosen.removeAll { $0 == id }
        // 第二步删掉的音频，也要从第三步的逐天安排里摘掉，
        // 否则它会"藏在"dayAssignments 里，保存后突然又回到计划中。
        for day in Array(dayAssignments.keys) {
            dayAssignments[day]?.removeAll { $0 == id }
        }
        if mode == .manual { ensureAllAssignments() }
    }

    private func field<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FitText(text: label, font: .system(size: 13, weight: .semibold), color: Palette.textSub, lines: 1)
            content()
        }
    }

    private func badge(_ text: String, _ fg: Color, _ bg: Color) -> some View {
        FitText(text: text, font: .system(size: 10, weight: .bold), color: fg, lines: 1)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(bg)
            .clipShape(Capsule())
    }

    /// 手动模式：把选中的音频按顺序均分到每天（只在没有手工改过时执行）
    private func ensureAllAssignments() {
        guard mode == .manual, !chosen.isEmpty else { return }
        if !customized { dayAssignments = distributed() }
        if selectedDay > totalDays { selectedDay = 1 }
    }

    private func distributed() -> [Int: [UUID]] {
        let total = max(totalDays, 1)
        let base = chosen.count / total
        var remainder = chosen.count % total
        var result: [Int: [UUID]] = [:]
        var cursor = 0
        for day in 1...total {
            var take = base
            if remainder > 0 { take += 1; remainder -= 1 }
            let end = min(cursor + take, chosen.count)
            result[day] = cursor < chosen.count ? Array(chosen[cursor..<end]) : []
            cursor = end
        }
        return result
    }

    private func ensureAssignment(for day: Int) {
        // 不能在这里调 distributed()：那会把用户手工排好的其他天全部重排。
        // 新出现的天默认空着，从「未编排 / 添加」补即可。
        if dayAssignments[day] == nil { dayAssignments[day] = [] }
    }

    private func loadExisting() {
        guard let id = editingID, let plan = app.allPlans().first(where: { $0.id == id }) else {
            chosen = []
            return
        }
        planName = plan.name
        mode = plan.mode
        totalDays = max(plan.totalDays, 1)
        startDate = plan.startDate
        useDay30 = plan.useDay30
        newPerDay = plan.newPerDay
        chosen = plan.trackIDs
        if mode == .manual {
            var map: [Int: [UUID]] = [:]
            for day in planDays where day.planID == id {
                map[day.dayIndex] = day.trackIDs
            }
            dayAssignments = map.isEmpty ? distributed() : map
            // 已有逐天安排 = 用户排过的，后续不允许被自动重排冲掉
            customized = !map.isEmpty
        }
        step = 1
    }

    private func save() {
        let plan: Plan
        if let id = editingID, let existing = app.allPlans().first(where: { $0.id == id }) {
            plan = existing
        } else {
            plan = Plan(name: planName)
            context.insert(plan)
        }
        plan.name = planName
        plan.mode = mode
        plan.startDate = startDate
        plan.useDay30 = useDay30
        plan.newPerDay = newPerDay
        plan.isPaused = false
        plan.trackIDs = chosen

        let pid = plan.id
        for day in planDays where day.planID == pid { context.delete(day) }
        for item in existingItems where item.planID == pid { context.delete(item) }
        let oldTasks = (try? context.fetch(FetchDescriptor<DailyTaskItem>(predicate: #Predicate { $0.planID == pid }))) ?? []
        for task in oldTasks { context.delete(task) }

        switch mode {
        case .manual:
            plan.totalDays = totalDays
            let auto = PlanEngine.autoDistribute(trackIDs: chosen, totalDays: totalDays, plan: plan)
            for d in auto {
                if let custom = dayAssignments[d.dayIndex] { d.trackIDs = custom }
                context.insert(d)
            }
        case .ebbinghaus:
            plan.totalDays = PlanEngine.ebbinghausTotalDays(trackCount: chosen.count,
                                                           newPerDay: newPerDay,
                                                           useDay30: useDay30)
            let items = PlanEngine.buildEbbinghausBatched(planID: pid, trackIDs: chosen,
                                                          startDate: startDate,
                                                          newPerDay: newPerDay,
                                                          useDay30: useDay30)
            for item in items { context.insert(item) }
        }

        try? context.save()
        app.refreshTodayTasks()
        saved = true
    }
}
