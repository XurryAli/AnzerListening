import SwiftUI
import SwiftData

// MARK: - 成就页数据
//
// 老实现的两个病根，都在"点进去要愣一下"上：
//
// 1. **在 body 里算**：`sevenDays` 每渲染一次就要对全部事件 filter 7 遍，
//    `streak` 更是 O(天数 × 事件数)；而且每次比较都现造一个 DateFormatter 把
//    日期转成 "yyyy-MM-dd"。几千条事件 × 42 个热力格子 = 十几万次对象分配。
// 2. **主线程上取数**：`@Query` 在 push 的同一拍把所有 PlayEvent 读进内存，
//    和转场动画抢主线程。
//
// 现在的做法：
//   · 数据在**后台 ModelContext** 取，主线程只负责画；
//   · 一次遍历聚合成「日序号 → 秒」的字典，其余全部是字典查询 / 集合运算；
//   · 结果缓存在 `StatsCache`，第二次进来直接用上次的数字先画，再静默刷新。

struct AchievementInput {
    struct Item {
        let day: Int
        let seconds: Double
        let trackID: UUID
        let repeats: Int
        let startAt: Date
        let completed: Bool
    }

    var items: [Item]
    var titles: [UUID: String]
    var today: Int
    var todayWeekday: Int
    var monthStart: Int
    var monthDays: Int
    var monthLeading: Int
    var lastMonthStart: Int
    var lastMonthDays: Int
    var weekdayChars: [String]
    var monthTitle: String
}

struct AchievementDigest {
    struct MonthCell: Identifiable {
        let id: Int            // 当月第几天
        let minutes: Int
        let isFuture: Bool
    }

    struct Bar: Identifiable {
        let id: Int            // 距今天的天数偏移
        let label: String
        let minutes: Int
        let isToday: Bool
    }

    struct TrackRow: Identifiable {
        let id: UUID
        let title: String
        let count: Int
        let last: Date
    }

    var monthMinutes: Int = 0
    var monthActiveDays: Int = 0
    var monthAvgMinutes: Int = 0
    var monthBestMinutes: Int = 0
    var lastMonthMinutes: Int = 0
    var totalMinutes: Int = 0
    var todayMinutes: Int = 0
    var weekMinutes: Int = 0
    var weekMax: Int = 1
    var streak: Int = 0
    var bestStreak: Int = 0
    var uniqueTracks: Int = 0
    var repeatCount: Int = 0
    var sessionCount: Int = 0
    var completedCount: Int = 0
    var cells: [MonthCell] = []
    var leadingBlanks: Int = 0
    var monthTitle: String = ""
    var bars: [Bar] = []
    var topTracks: [TrackRow] = []

    static func build(_ input: AchievementInput) -> AchievementDigest {
        var digest = AchievementDigest()

        var perDay: [Int: Double] = [:]
        var trackCount: [UUID: Int] = [:]
        var trackLast: [UUID: Date] = [:]
        var repeats = 0
        var totalSeconds = 0.0
        var sessions = 0
        var completed = 0

        for item in input.items {
            perDay[item.day, default: 0] += item.seconds
            totalSeconds += item.seconds
            repeats += item.repeats
            sessions += 1
            if item.completed { completed += 1 }
            trackCount[item.trackID, default: 0] += 1
            if let last = trackLast[item.trackID] {
                if item.startAt > last { trackLast[item.trackID] = item.startAt }
            } else {
                trackLast[item.trackID] = item.startAt
            }
        }

        // 本月
        var monthSeconds = 0.0
        var activeDays = 0
        var bestMinutes = 0
        var cells: [MonthCell] = []
        cells.reserveCapacity(input.monthDays)
        for offset in 0..<input.monthDays {
            let index = input.monthStart + offset
            let seconds = perDay[index] ?? 0
            let minutes = Int((seconds / 60).rounded())
            monthSeconds += seconds
            if minutes > 0 { activeDays += 1 }
            if minutes > bestMinutes { bestMinutes = minutes }
            cells.append(MonthCell(id: offset + 1, minutes: minutes, isFuture: index > input.today))
        }

        // 上月
        var lastMonthSeconds = 0.0
        for offset in 0..<input.lastMonthDays {
            lastMonthSeconds += perDay[input.lastMonthStart + offset] ?? 0
        }

        // 最近 7 天
        var maxBar = 1
        var bars: [Bar] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            let minutes = Int(((perDay[input.today - offset] ?? 0) / 60).rounded())
            if minutes > maxBar { maxBar = minutes }
            let weekday = ((input.todayWeekday - offset) % 7 + 7) % 7
            bars.append(Bar(id: offset,
                            label: input.weekdayChars[weekday],
                            minutes: minutes,
                            isToday: offset == 0))
        }

        // 连续天数 / 最长连续
        var active: Set<Int> = []
        for (day, seconds) in perDay where seconds > 0 { active.insert(day) }
        var cursor = input.today
        if !active.contains(cursor) { cursor -= 1 }
        var streak = 0
        while active.contains(cursor) {
            streak += 1
            cursor -= 1
        }
        var best = 0
        var run = 0
        var previous = Int.min
        for day in active.sorted() {
            if day == previous + 1 { run += 1 } else { run = 1 }
            if run > best { best = run }
            previous = day
        }

        // 听得最多的几首
        let ranked = trackCount.keys.sorted { a, b in
            let ca = trackCount[a] ?? 0
            let cb = trackCount[b] ?? 0
            if ca != cb { return ca > cb }
            return (trackLast[a] ?? .distantPast) > (trackLast[b] ?? .distantPast)
        }
        digest.topTracks = ranked.prefix(6).map { id in
            TrackRow(id: id,
                     title: input.titles[id] ?? "未知音频",
                     count: trackCount[id] ?? 0,
                     last: trackLast[id] ?? Date())
        }

        digest.monthMinutes = Int((monthSeconds / 60).rounded())
        digest.monthActiveDays = activeDays
        digest.monthAvgMinutes = activeDays > 0 ? digest.monthMinutes / activeDays : 0
        digest.monthBestMinutes = bestMinutes
        digest.lastMonthMinutes = Int((lastMonthSeconds / 60).rounded())
        digest.totalMinutes = Int((totalSeconds / 60).rounded())
        digest.todayMinutes = Int(((perDay[input.today] ?? 0) / 60).rounded())
        digest.weekMinutes = bars.reduce(0) { $0 + $1.minutes }
        digest.weekMax = maxBar
        digest.streak = streak
        digest.bestStreak = best
        digest.uniqueTracks = trackCount.count
        digest.repeatCount = repeats
        digest.sessionCount = sessions
        digest.completedCount = completed
        digest.cells = cells
        digest.leadingBlanks = input.monthLeading
        digest.monthTitle = input.monthTitle
        digest.bars = bars
        return digest
    }
}

/// 上次算好的结果：再次进入页面先用它画，避免"白屏 → 数字跳一下"。
enum StatsCache {
    static var digest: AchievementDigest?
}

// MARK: - 统一的卡通图标
//
// 全站一个配方：**本色实心 + 白色内胆 + 深色细节**，同样的圆角、同样的线宽，
// 在 26pt 下依然能认出来，凑成一面徽章墙也不会花。
// 全部用 Path 画，不用 emoji、不用 SF Symbol、不打包图片。

struct AchievementArt: View {
    enum Kind {
        case flame          // 连续打卡
        case clock          // 累计时长
        case headphones     // 听过音频
        case cycle          // 复读次数
        case target         // 完成度
        case medal          // 徽章
        case calendar       // 本月打卡
        case star           // 装饰
        case trophy         // 奖杯（首页/头部吉祥物）
    }

    let kind: Kind
    var tint: Color = Palette.primary
    var deep: Color = Palette.primaryDark
    var inner: Color = Color.white.opacity(0.94)

    var body: some View {
        Canvas { ctx, size in
            Self.draw(kind, &ctx, size, tint: tint, deep: deep, inner: inner)
        }
        .accessibilityHidden(true)
    }

    private static func draw(_ kind: Kind,
                             _ ctx: inout GraphicsContext,
                             _ size: CGSize,
                             tint: Color,
                             deep: Color,
                             inner: Color) {
        let side = min(size.width, size.height)
        guard side > 2 else { return }
        let s = side / 48
        let t = CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                  tx: (size.width - 48 * s) / 2,
                                  ty: (size.height - 48 * s) / 2)

        let m = GraphicsContext.Shading.color(tint)
        let d = GraphicsContext.Shading.color(deep)
        let l = GraphicsContext.Shading.color(inner)
        func line(_ width: CGFloat) -> StrokeStyle {
            StrokeStyle(lineWidth: width * s, lineCap: .round, lineJoin: .round)
        }

        switch kind {
        case .flame:
            var outer = Path()
            outer.move(to: CGPoint(x: 24, y: 4))
            outer.addCurve(to: CGPoint(x: 38, y: 27),
                           control1: CGPoint(x: 32, y: 12), control2: CGPoint(x: 38, y: 18))
            outer.addCurve(to: CGPoint(x: 24, y: 44),
                           control1: CGPoint(x: 38, y: 36), control2: CGPoint(x: 32, y: 44))
            outer.addCurve(to: CGPoint(x: 10, y: 27),
                           control1: CGPoint(x: 16, y: 44), control2: CGPoint(x: 10, y: 36))
            outer.addCurve(to: CGPoint(x: 24, y: 4),
                           control1: CGPoint(x: 10, y: 18), control2: CGPoint(x: 16, y: 12))
            outer.closeSubpath()
            ctx.fill(outer.applying(t), with: m)

            var innerFlame = Path()
            innerFlame.move(to: CGPoint(x: 24, y: 21))
            innerFlame.addCurve(to: CGPoint(x: 32, y: 32),
                                control1: CGPoint(x: 28, y: 25), control2: CGPoint(x: 32, y: 28))
            innerFlame.addCurve(to: CGPoint(x: 24, y: 40),
                                control1: CGPoint(x: 32, y: 36), control2: CGPoint(x: 28, y: 40))
            innerFlame.addCurve(to: CGPoint(x: 16, y: 32),
                                control1: CGPoint(x: 20, y: 40), control2: CGPoint(x: 16, y: 36))
            innerFlame.addCurve(to: CGPoint(x: 24, y: 21),
                                control1: CGPoint(x: 16, y: 28), control2: CGPoint(x: 20, y: 26))
            innerFlame.closeSubpath()
            ctx.fill(innerFlame.applying(t), with: l)

        case .clock:
            ctx.fill(Path(ellipseIn: CGRect(x: 9.5, y: 2.5, width: 9, height: 9)).applying(t), with: m)
            ctx.fill(Path(ellipseIn: CGRect(x: 29.5, y: 2.5, width: 9, height: 9)).applying(t), with: m)
            ctx.fill(Path(ellipseIn: CGRect(x: 6, y: 9, width: 36, height: 36)).applying(t), with: m)
            ctx.fill(Path(ellipseIn: CGRect(x: 10.5, y: 13.5, width: 27, height: 27)).applying(t), with: l)
            var hands = Path()
            hands.move(to: CGPoint(x: 24, y: 27))
            hands.addLine(to: CGPoint(x: 24, y: 18))
            hands.move(to: CGPoint(x: 24, y: 27))
            hands.addLine(to: CGPoint(x: 30, y: 29.5))
            ctx.stroke(hands.applying(t), with: d, style: line(2.9))
            ctx.fill(Path(ellipseIn: CGRect(x: 22.3, y: 25.3, width: 3.4, height: 3.4)).applying(t), with: d)
            var feet = Path()
            feet.move(to: CGPoint(x: 16.5, y: 43.5))
            feet.addLine(to: CGPoint(x: 13.5, y: 46.5))
            feet.move(to: CGPoint(x: 31.5, y: 43.5))
            feet.addLine(to: CGPoint(x: 34.5, y: 46.5))
            ctx.stroke(feet.applying(t), with: d, style: line(2.7))

        case .headphones:
            var band = Path()
            band.addArc(center: CGPoint(x: 24, y: 26), radius: 14,
                        startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            ctx.stroke(band.applying(t), with: m, style: line(5))
            ctx.fill(Path(roundedRect: CGRect(x: 6, y: 22.5, width: 10.5, height: 18.5),
                          cornerRadius: 5.2).applying(t), with: m)
            ctx.fill(Path(roundedRect: CGRect(x: 31.5, y: 22.5, width: 10.5, height: 18.5),
                          cornerRadius: 5.2).applying(t), with: m)
            ctx.fill(Path(roundedRect: CGRect(x: 9.4, y: 26.2, width: 3.7, height: 11),
                          cornerRadius: 1.85).applying(t), with: l)
            ctx.fill(Path(roundedRect: CGRect(x: 34.9, y: 26.2, width: 3.7, height: 11),
                          cornerRadius: 1.85).applying(t), with: l)

        case .cycle:
            let radius: CGFloat = 12.5
            var upper = Path()
            upper.addArc(center: CGPoint(x: 24, y: 24), radius: radius,
                         startAngle: .degrees(190), endAngle: .degrees(330), clockwise: false)
            ctx.stroke(upper.applying(t), with: m, style: line(4.4))
            ctx.fill(arrowHead(angle: 330, radius: radius, size: 5.8, clockwise: true).applying(t), with: m)

            var lower = Path()
            lower.addArc(center: CGPoint(x: 24, y: 24), radius: radius,
                         startAngle: .degrees(10), endAngle: .degrees(150), clockwise: false)
            ctx.stroke(lower.applying(t), with: m, style: line(4.4))
            ctx.fill(arrowHead(angle: 150, radius: radius, size: 5.8, clockwise: true).applying(t), with: m)

        case .target:
            ctx.fill(Path(ellipseIn: CGRect(x: 8, y: 8, width: 32, height: 32)).applying(t), with: m)
            ctx.fill(Path(ellipseIn: CGRect(x: 12.5, y: 12.5, width: 23, height: 23)).applying(t), with: l)
            ctx.fill(Path(ellipseIn: CGRect(x: 17, y: 17, width: 14, height: 14)).applying(t), with: m)
            ctx.fill(Path(ellipseIn: CGRect(x: 21, y: 21, width: 6, height: 6)).applying(t), with: l)

        case .medal:
            let leftSpin = CGAffineTransform(translationX: 19, y: 12)
                .rotated(by: 0.30)
                .translatedBy(x: -19, y: -12)
            let rightSpin = CGAffineTransform(translationX: 29, y: 12)
                .rotated(by: -0.30)
                .translatedBy(x: -29, y: -12)
            ctx.fill(Path(roundedRect: CGRect(x: 16.4, y: 6, width: 6, height: 16),
                          cornerRadius: 2.6).applying(leftSpin).applying(t), with: m)
            ctx.fill(Path(roundedRect: CGRect(x: 25.6, y: 6, width: 6, height: 16),
                          cornerRadius: 2.6).applying(rightSpin).applying(t), with: m)
            ctx.fill(Path(ellipseIn: CGRect(x: 13, y: 9, width: 22, height: 22)).applying(t), with: m)
            ctx.fill(Path(ellipseIn: CGRect(x: 16, y: 12, width: 16, height: 16)).applying(t), with: l)
            ctx.fill(starPath(center: CGPoint(x: 24, y: 20), radius: 6.4, inner: 0.46).applying(t), with: m)

        case .calendar:
            ctx.fill(Path(roundedRect: CGRect(x: 15, y: 4.5, width: 4.4, height: 9),
                          cornerRadius: 2.2).applying(t), with: d)
            ctx.fill(Path(roundedRect: CGRect(x: 28.6, y: 4.5, width: 4.4, height: 9),
                          cornerRadius: 2.2).applying(t), with: d)
            ctx.fill(Path(roundedRect: CGRect(x: 7.5, y: 10, width: 33, height: 32),
                          cornerRadius: 7).applying(t), with: m)
            ctx.fill(Path(roundedRect: CGRect(x: 11.5, y: 20.5, width: 25, height: 17.5),
                          cornerRadius: 4).applying(t), with: l)
            for row in 0..<2 {
                for column in 0..<3 {
                    let x = 15.6 + CGFloat(column) * 6.4
                    let y = 25.2 + CGFloat(row) * 6.2
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 3.4, height: 3.4)).applying(t), with: m)
                }
            }

        case .star:
            ctx.fill(starPath(center: CGPoint(x: 24, y: 24), radius: 18, inner: 0.5).applying(t), with: m)

        case .trophy:
            var handleLeft = Path()
            handleLeft.addArc(center: CGPoint(x: 12, y: 16.5), radius: 4.6,
                              startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
            ctx.stroke(handleLeft.applying(t), with: m, style: line(3.1))

            var handleRight = Path()
            handleRight.addArc(center: CGPoint(x: 36, y: 16.5), radius: 4.6,
                               startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            ctx.stroke(handleRight.applying(t), with: m, style: line(3.1))

            var cup = Path()
            cup.move(to: CGPoint(x: 13, y: 10.5))
            cup.addLine(to: CGPoint(x: 35, y: 10.5))
            cup.addLine(to: CGPoint(x: 34, y: 20.5))
            cup.addCurve(to: CGPoint(x: 24, y: 31),
                         control1: CGPoint(x: 33.5, y: 26.5), control2: CGPoint(x: 29, y: 31))
            cup.addCurve(to: CGPoint(x: 14, y: 20.5),
                         control1: CGPoint(x: 19, y: 31), control2: CGPoint(x: 14.5, y: 26.5))
            cup.closeSubpath()
            ctx.fill(cup.applying(t), with: m)

            ctx.fill(Path(roundedRect: CGRect(x: 21.4, y: 29.5, width: 5.2, height: 7),
                          cornerRadius: 2.6).applying(t), with: m)
            ctx.fill(Path(roundedRect: CGRect(x: 14.5, y: 35.5, width: 19, height: 6),
                          cornerRadius: 3).applying(t), with: m)

            ctx.fill(Path(ellipseIn: CGRect(x: 19.2, y: 17, width: 3.2, height: 3.2)).applying(t), with: d)
            ctx.fill(Path(ellipseIn: CGRect(x: 25.6, y: 17, width: 3.2, height: 3.2)).applying(t), with: d)
            var smile = Path()
            smile.move(to: CGPoint(x: 20.4, y: 22))
            smile.addQuadCurve(to: CGPoint(x: 27.6, y: 22), control: CGPoint(x: 24, y: 25.2))
            ctx.stroke(smile.applying(t), with: d, style: line(1.9))
        }
    }
}

// MARK: - 几何小工具（单位坐标 48×48）

private func starPath(center: CGPoint, radius: CGFloat, inner: CGFloat) -> Path {
    var path = Path()
    for i in 0..<10 {
        let r = i % 2 == 0 ? radius : radius * inner
        let angle = -Double.pi / 2 + Double(i) * Double.pi / 5
        let point = CGPoint(x: center.x + CGFloat(cos(angle)) * r,
                            y: center.y + CGFloat(sin(angle)) * r)
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
}

/// 圆弧末端的箭头（沿切线方向）
private func arrowHead(angle: CGFloat, radius: CGFloat, size: CGFloat, clockwise: Bool) -> Path {
    let center = CGPoint(x: 24, y: 24)
    let radians = Double(angle) * .pi / 180
    let base = CGPoint(x: center.x + CGFloat(cos(radians)) * radius,
                       y: center.y + CGFloat(sin(radians)) * radius)
    let dirX = CGFloat(clockwise ? -sin(radians) : sin(radians))
    let dirY = CGFloat(clockwise ? cos(radians) : -cos(radians))
    let apex = CGPoint(x: base.x + dirX * size, y: base.y + dirY * size)
    let bx = -dirY
    let by = dirX
    let back = size * 0.18
    let p1 = CGPoint(x: base.x + bx * size * 0.95 - dirX * back,
                     y: base.y + by * size * 0.95 - dirY * back)
    let p2 = CGPoint(x: base.x - bx * size * 0.95 - dirX * back,
                     y: base.y - by * size * 0.95 - dirY * back)
    var path = Path()
    path.move(to: p1)
    path.addLine(to: apex)
    path.addLine(to: p2)
    path.closeSubpath()
    return path
}

// MARK: - 徽章模型

struct BadgeModel: Identifiable {
    let id: String
    let art: AchievementArt.Kind
    let title: String
    let valueText: String
    let unit: String
    let progress: Double
    let hint: String
    let tint: Color
    let deep: Color
    let unlocked: Bool
}

private enum StatsTint {
    static let heroEnd = Color(light: "FF9159", dark: "FF7E63")
    static let amber = Color(light: "E0940F", dark: "FFC15E")
    static let amberDeep = Color(light: "AC6E08", dark: "FFD98A")
    static let rose = Color(light: "E0577A", dark: "FF86A4")
    static let roseDeep = Color(light: "BB3A5C", dark: "FFB6C8")
    static let violetDeep = Color(light: "7C5BE6", dark: "CFC2FF")
}

// MARK: - 成就页

struct StatsView: View {
    @Environment(\.modelContext) private var context
    @State private var digest: AchievementDigest?
    @State private var pulse = false

    private let weekdayLabels = ["日", "一", "二", "三", "四", "五", "六"]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 16) {
                if let d = digest {
                    heroCard(d)
                    monthCard(d)
                    weekCard(d)
                    badgeSection(d)
                    trackCard(d)
                    footer
                } else {
                    skeleton
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 40)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .appBackdrop()
        .navigationTitle("成就")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
    }

    // MARK: 取数

    private func reload() async {
        // 先摆上一次的结果：翻回来时数字立刻就在，不用等取数
        if digest == nil, let cached = StatsCache.digest { digest = cached }

        // 让转场动画先跑完，再干活（哪怕只省 80ms，体感差别很大）
        try? await Task.sleep(nanoseconds: 80_000_000)
        if Task.isCancelled { return }

        let container = context.container
        let result: AchievementDigest? = await Task.detached(priority: .userInitiated) { () -> AchievementDigest? in
            let background = ModelContext(container)
            guard let events = try? background.fetch(FetchDescriptor<PlayEvent>()),
                  let tracks = try? background.fetch(FetchDescriptor<Track>()) else { return nil }
            let input = StatsView.makeInput(events: events, tracks: tracks)
            return AchievementDigest.build(input)
        }.value

        if let result {
            StatsCache.digest = result
            withAnimation(.easeOut(duration: 0.28)) { digest = result }
            return
        }

        // 后台上下文取数失败时的兜底：退回主上下文取一次（慢一点，但不会空白）
        let events = (try? context.fetch(FetchDescriptor<PlayEvent>())) ?? []
        let tracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        let input = StatsView.makeInput(events: events, tracks: tracks)
        let fallback = await Task.detached(priority: .userInitiated) {
            AchievementDigest.build(input)
        }.value
        StatsCache.digest = fallback
        withAnimation(.easeOut(duration: 0.28)) { digest = fallback }
    }

    private static func makeInput(events: [PlayEvent], tracks: [Track]) -> AchievementInput {
        let calendar = DateUtil.calendar
        let now = Date()
        let todayIndex = DateUtil.dayIndex(now)

        let monthStartDate = DateUtil.startOfMonth(now)
        let monthStart = DateUtil.dayIndex(monthStartDate)
        let monthDays = calendar.range(of: .day, in: .month, for: monthStartDate)?.count ?? 30
        let leading = calendar.component(.weekday, from: monthStartDate) - 1

        let lastStartDate = calendar.date(byAdding: .month, value: -1, to: monthStartDate) ?? monthStartDate
        let lastDays = calendar.range(of: .day, in: .month, for: lastStartDate)?.count ?? 30

        var titles: [UUID: String] = [:]
        titles.reserveCapacity(tracks.count)
        for track in tracks { titles[track.id] = track.title }

        var items: [AchievementInput.Item] = []
        items.reserveCapacity(events.count)
        for event in events {
            items.append(AchievementInput.Item(day: DateUtil.dayIndex(event.startAt),
                                               seconds: event.playedDuration,
                                               trackID: event.trackID,
                                               repeats: event.abRepeatCount,
                                               startAt: event.startAt,
                                               completed: event.completed))
        }

        return AchievementInput(items: items,
                                titles: titles,
                                today: todayIndex,
                                todayWeekday: calendar.component(.weekday, from: now) - 1,
                                monthStart: monthStart,
                                monthDays: monthDays,
                                monthLeading: leading,
                                lastMonthStart: DateUtil.dayIndex(lastStartDate),
                                lastMonthDays: lastDays,
                                weekdayChars: ["日", "一", "二", "三", "四", "五", "六"],
                                monthTitle: "\(calendar.component(.month, from: now))月")
    }

    // MARK: 头部：本月累计

    private func heroCard(_ d: AchievementDigest) -> some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(LinearGradient(colors: [Palette.primary, StatsTint.heroEnd],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))

            Circle()
                .fill(Color.white.opacity(0.20))
                .frame(width: 168, height: 168)
                .blur(radius: 42)
                .offset(x: -34, y: -86)

            Circle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 132, height: 132)
                .blur(radius: 36)
                .offset(x: 66, y: 96)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    FitText(text: "本月累计听力",
                            font: .system(size: 12, weight: .semibold),
                            color: .white.opacity(0.92))
                    Spacer(minLength: 0)
                    FitText(text: d.monthTitle,
                            font: .system(size: 10.5, weight: .bold),
                            color: .white,
                            alignment: .center)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.20))
                        .clipShape(Capsule())
                }

                HStack(alignment: .center, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        FitText(text: "\(d.monthMinutes)",
                                font: .system(size: 46, weight: .heavy, design: .rounded),
                                color: .white,
                                monospaced: true)
                        FitText(text: "分钟",
                                font: .system(size: 13, weight: .bold),
                                color: .white.opacity(0.9))
                    }
                    Spacer(minLength: 0)

                    AchievementArt(kind: .trophy,
                                   tint: .white,
                                   deep: Palette.primaryDark,
                                   inner: Color.white.opacity(0.30))
                        .frame(width: 76, height: 76)
                        .rotationEffect(.degrees(-6))
                        .frame(width: 84, height: 84)
                }

                subtitleLine(d)

                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: 1)

                HStack(spacing: 0) {
                    heroStat("\(d.streak)", "天连续")
                    heroDivider
                    heroStat("\(d.uniqueTracks)", "首听过")
                    heroDivider
                    heroStat("\(d.monthActiveDays)", "天打卡")
                }
            }
            .padding(20)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Palette.primary.opacity(0.26), radius: 18, x: 0, y: 10)
    }

    private func subtitleLine(_ d: AchievementDigest) -> some View {
        let diff = d.monthMinutes - d.lastMonthMinutes
        var text = "日均 \(d.monthAvgMinutes) 分钟"
        if d.sessionCount == 0 {
            text = "今天听完一首，这里就亮起来"
        } else if d.lastMonthMinutes > 0 && diff > 0 {
            text += " · 比上月多 \(diff) 分钟"
        } else if d.lastMonthMinutes > 0 && diff < 0 {
            text += " · 比上月少 \(-diff) 分钟"
        }
        return FitText(text: text,
                       font: .system(size: 10.5, weight: .semibold),
                       color: .white.opacity(0.88),
                       lines: 1)
    }

    private func heroStat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 3) {
            FitText(text: value,
                    font: .system(size: 17, weight: .heavy, design: .rounded),
                    color: .white,
                    alignment: .center,
                    monospaced: true)
                .frame(maxWidth: .infinity)
            FitText(text: label,
                    font: .system(size: 10, weight: .medium),
                    color: .white.opacity(0.82),
                    alignment: .center)
                .frame(maxWidth: .infinity)
        }
    }

    private var heroDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.18))
            .frame(width: 1, height: 26)
    }

    // MARK: 本月热力图

    private func monthCard(_ d: AchievementDigest) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            sectionHeader("这个月的足迹",
                          trailing: d.monthActiveDays > 0 ? "已听 \(d.monthActiveDays) 天" : "还没开始")

            VStack(spacing: 7) {
                HStack(spacing: 0) {
                    ForEach(weekdayLabels, id: \.self) { label in
                        FitText(text: label,
                                font: .system(size: 9.5, weight: .semibold),
                                color: Palette.textSub,
                                alignment: .center)
                            .frame(maxWidth: .infinity)
                    }
                }

                LazyVGrid(columns: heatColumns, spacing: 6) {
                    ForEach(0..<d.leadingBlanks, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.clear)
                            .aspectRatio(1, contentMode: .fit)
                    }
                    ForEach(d.cells) { cell in
                        heatCell(cell)
                    }
                }
            }

            heatLegend(d)
        }
        .padding(16)
        .cardSurface(radius: 22, shadow: false)
    }

    private var heatColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
    }

    private func heatCell(_ cell: AchievementDigest.MonthCell) -> some View {
        let level = heatLevel(cell.minutes)
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(heatColor(level))
            if cell.isFuture {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.field.opacity(0.7))
            }
            if cell.isFuture {
                FitText(text: "\(cell.id)",
                        font: .system(size: 9.5, weight: .medium),
                        color: Palette.textSub.opacity(0.45),
                        alignment: .center)
            } else {
                FitText(text: "\(cell.id)",
                        font: .system(size: 9.5, weight: .bold),
                        color: level >= 3 ? .white : Palette.textSub,
                        alignment: .center)
            }
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(level == 0 ? Color.clear : Color.white.opacity(0.16), lineWidth: 1)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func heatLevel(_ minutes: Int) -> Int {
        switch minutes {
        case 0: return 0
        case 1..<5: return 1
        case 5..<15: return 2
        case 15..<30: return 3
        default: return 4
        }
    }

    private func heatColor(_ level: Int) -> Color {
        switch level {
        case 0: return Palette.field
        case 1: return Palette.primary.opacity(0.18)
        case 2: return Palette.primary.opacity(0.38)
        case 3: return Palette.primary.opacity(0.64)
        default: return Palette.primary
        }
    }

    private func heatLegend(_ d: AchievementDigest) -> some View {
        HStack(spacing: 5) {
            FitText(text: "少", font: .system(size: 9), color: Palette.textSub)
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(heatColor(level))
                    .frame(width: 11, height: 11)
            }
            FitText(text: "多", font: .system(size: 9), color: Palette.textSub)
            Spacer(minLength: 8)
            FitText(text: d.monthBestMinutes > 0 ? "最长一天 \(d.monthBestMinutes) 分钟" : "听完一分钟就会点亮一格",
                    font: .system(size: 9, weight: .medium),
                    color: Palette.textSub,
                    lines: 1)
        }
    }

    // MARK: 最近 7 天

    private func weekCard(_ d: AchievementDigest) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("最近七天",
                          trailing: d.weekMinutes > 0 ? "本周 \(d.weekMinutes) 分钟" : "本周还没有记录")

            HStack(alignment: .bottom, spacing: 9) {
                ForEach(d.bars) { bar in
                    VStack(spacing: 6) {
                        FitText(text: bar.minutes > 0 ? "\(bar.minutes)" : "",
                                font: .system(size: 9, weight: .bold),
                                color: bar.isToday ? Palette.primaryDark : Palette.textSub,
                                alignment: .center)
                            .frame(height: 12)

                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Palette.field)
                                .frame(height: 92)
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(LinearGradient(colors: bar.isToday
                                                     ? [Palette.primary, Palette.primary]
                                                     : [Palette.primary.opacity(0.34), Palette.primary.opacity(0.72)],
                                                     startPoint: .bottom, endPoint: .top))
                                .frame(height: barHeight(bar.minutes, maximum: d.weekMax))
                        }
                        .frame(height: 92)

                        FitText(text: bar.isToday ? "今" : bar.label,
                                font: .system(size: 10, weight: bar.isToday ? .heavy : .medium),
                                color: bar.isToday ? Palette.primaryDark : Palette.textSub,
                                alignment: .center)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(16)
        .cardSurface(radius: 22, shadow: false)
    }

    private func barHeight(_ minutes: Int, maximum: Int) -> CGFloat {
        guard minutes > 0 else { return 0 }
        let ratio = CGFloat(minutes) / CGFloat(max(maximum, 1))
        return max(7, ratio * 92)
    }

    // MARK: 徽章墙

    private func badgeSection(_ d: AchievementDigest) -> some View {
        let models = badges(d)
        let earned = models.filter { $0.unlocked }.count
        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader("成长徽章", trailing: "已获得 \(earned) 枚")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(models) { model in
                    badgeCard(model)
                }
            }
        }
    }

    private func badges(_ d: AchievementDigest) -> [BadgeModel] {
        let duration = durationValue(d.totalMinutes)
        let earnedCount = [
            d.streak >= 3,
            d.totalMinutes >= 60,
            d.uniqueTracks >= 5,
            d.repeatCount >= 10,
            d.monthActiveDays >= 5
        ].filter { $0 }.count

        return [
            makeBadge(id: "streak", art: .flame, title: "连续打卡",
                      value: d.streak, display: ("\(d.streak)", "天"),
                      tiers: [3, 7, 30], unit: "天",
                      tint: Palette.primary, deep: Palette.primaryDark),

            makeBadge(id: "duration", art: .clock, title: "累计时长",
                      value: d.totalMinutes, display: (duration.text, duration.unit),
                      tiers: [60, 300, 1200], unit: "分钟",
                      tint: Palette.sky, deep: Palette.skyDark),

            makeBadge(id: "tracks", art: .headphones, title: "听过音频",
                      value: d.uniqueTracks, display: ("\(d.uniqueTracks)", "首"),
                      tiers: [5, 20, 60], unit: "首",
                      tint: Palette.mint, deep: Palette.mintDark),

            makeBadge(id: "repeat", art: .cycle, title: "复读次数",
                      value: d.repeatCount, display: ("\(d.repeatCount)", "次"),
                      tiers: [10, 50, 200], unit: "次",
                      tint: Palette.purple, deep: StatsTint.violetDeep),

            makeBadge(id: "monthdays", art: .calendar, title: "本月打卡",
                      value: d.monthActiveDays, display: ("\(d.monthActiveDays)", "天"),
                      tiers: [5, 12, 20], unit: "天",
                      tint: StatsTint.amber, deep: StatsTint.amberDeep),

            makeBadge(id: "collection", art: .medal, title: "徽章收集",
                      value: earnedCount, display: ("\(earnedCount)", "枚"),
                      tiers: [2, 4, 5], unit: "枚",
                      tint: StatsTint.rose, deep: StatsTint.roseDeep)
        ]
    }

    private func makeBadge(id: String,
                           art: AchievementArt.Kind,
                           title: String,
                           value: Int,
                           display: (text: String, unit: String),
                           tiers: [Int],
                           unit: String,
                           tint: Color,
                           deep: Color) -> BadgeModel {
        let level = tiers.filter { value >= $0 }.count
        let unlocked = level > 0
        let next = tiers.first { value < $0 }

        var progress: Double = 1
        if let next {
            let previous = level > 0 ? tiers[level - 1] : 0
            let span = max(next - previous, 1)
            progress = min(1, max(0, Double(value - previous) / Double(span)))
        }

        var hint: String
        if let next {
            hint = unlocked ? "下一枚 \(next) \(unit)" : "还差 \(next - value) \(unit) 解锁"
        } else {
            hint = "已达最高级"
        }
        if value == 0 && !unlocked { hint = "还没有开始" }

        return BadgeModel(id: id,
                          art: art,
                          title: title,
                          valueText: display.text,
                          unit: display.unit,
                          progress: progress,
                          hint: hint,
                          tint: tint,
                          deep: deep,
                          unlocked: unlocked)
    }

    private func durationValue(_ minutes: Int) -> (text: String, unit: String) {
        if minutes >= 60 {
            return (String(format: "%.1f", Double(minutes) / 60.0), "小时")
        }
        return ("\(minutes)", "分钟")
    }

    private func badgeCard(_ model: BadgeModel) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(model.unlocked ? model.tint.opacity(0.15) : Palette.field)
                    AchievementArt(kind: model.art,
                                   tint: model.unlocked ? model.tint : Palette.textSub.opacity(0.7),
                                   deep: model.unlocked ? model.deep : Palette.textSub)
                        .frame(width: 26, height: 26)
                }
                .frame(width: 42, height: 42)

                Spacer(minLength: 0)

                FitText(text: model.unlocked ? "已获得" : "未解锁",
                        font: .system(size: 8.5, weight: .bold),
                        color: model.unlocked ? model.deep : Palette.textSub,
                        alignment: .center)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background((model.unlocked ? model.tint : Palette.textSub).opacity(0.12))
                    .clipShape(Capsule())
            }

            VStack(alignment: .leading, spacing: 1) {
                FitText(text: model.title,
                        font: .system(size: 12, weight: .bold),
                        color: Palette.text,
                        lines: 1)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    FitText(text: model.valueText,
                            font: .system(size: 21, weight: .heavy, design: .rounded),
                            color: model.unlocked ? model.deep : Palette.textSub,
                            monospaced: true)
                    FitText(text: model.unit,
                            font: .system(size: 10, weight: .semibold),
                            color: Palette.textSub)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.field)
                    Capsule()
                        .fill(model.unlocked ? model.tint : Palette.textSub.opacity(0.45))
                        .frame(width: max(5, geo.size.width * CGFloat(model.progress)))
                }
            }
            .frame(height: 5)

            FitText(text: model.hint,
                    font: .system(size: 9, weight: .medium),
                    color: Palette.textSub,
                    lines: 1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(model.unlocked ? model.tint.opacity(0.06) : Palette.field.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(model.unlocked ? model.tint.opacity(0.16) : Palette.hairline,
                              lineWidth: 1)
        )
    }

    // MARK: 排行

    private func trackCard(_ d: AchievementDigest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("听得最多的几首",
                          trailing: d.uniqueTracks > 0 ? "共 \(d.uniqueTracks) 首" : nil)

            if d.topTracks.isEmpty {
                emptyHint("听完一首完整的音频，这里就会排上名次")
            } else {
                let top = d.topTracks.first?.count ?? 1
                VStack(spacing: 0) {
                    ForEach(Array(d.topTracks.enumerated()), id: \.element.id) { index, row in
                        trackRow(index: index, row: row, top: top)
                        if index != d.topTracks.count - 1 {
                            Divider()
                                .background(Palette.line)
                                .padding(.leading, 40)
                        }
                    }
                }
            }
        }
        .padding(16)
        .cardSurface(radius: 22, shadow: false)
    }

    private func trackRow(index: Int, row: AchievementDigest.TrackRow, top: Int) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(index == 0 ? Palette.primary.opacity(0.16) : Palette.field)
                FitText(text: "\(index + 1)",
                        font: .system(size: 10.5, weight: .heavy),
                        color: index == 0 ? Palette.primaryDark : Palette.textSub,
                        alignment: .center)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 5) {
                FitText(text: row.title,
                        font: .system(size: 12.5, weight: .semibold),
                        lines: 1)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.field)
                        Capsule()
                            .fill(index == 0 ? Palette.primary : Palette.primary.opacity(0.45))
                            .frame(width: max(4, geo.size.width * CGFloat(Double(row.count) / Double(max(top, 1)))))
                    }
                }
                .frame(height: 4)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 2) {
                FitText(text: "\(row.count) 次",
                        font: .system(size: 11, weight: .heavy),
                        color: index == 0 ? Palette.primaryDark : Palette.primary,
                        alignment: .trailing)
                FitText(text: DateUtil.friendlyDate(row.last),
                        font: .system(size: 9),
                        color: Palette.textSub,
                        alignment: .trailing)
            }
        }
        .padding(.vertical, 9)
    }

    private func emptyHint(_ text: String) -> some View {
        HStack(spacing: 8) {
            AchievementArt(kind: .star, tint: Palette.primary.opacity(0.5),
                           deep: Palette.primaryDark, inner: Color.white)
                .frame(width: 20, height: 20)
            FitText(text: text, font: .system(size: 11), color: Palette.textSub, lines: 2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    }

    // MARK: 通用件

    private func sectionHeader(_ title: String, trailing: String? = nil) -> some View {
        HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Palette.primary)
                .frame(width: 3, height: 13)
            FitText(text: title, font: .system(size: 14.5, weight: .heavy), lines: 1)
            Spacer(minLength: 0)
            if let trailing {
                FitText(text: trailing,
                        font: .system(size: 10.5, weight: .semibold),
                        color: Palette.textSub,
                        lines: 1)
            }
        }
    }

    private var skeleton: some View {
        VStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Palette.field)
                .frame(height: 206)
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Palette.field)
                .frame(height: 274)
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Palette.field)
                .frame(height: 186)
        }
        .opacity(pulse ? 0.55 : 0.9)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 4) {
            FitText(text: "每一分钟都来自你真实听完的音频",
                    font: .system(size: 10.5),
                    color: Palette.textSub.opacity(0.8),
                    alignment: .center)
            FitText(text: "记录只保存在这台设备上",
                    font: .system(size: 9.5),
                    color: Palette.textSub.opacity(0.6),
                    alignment: .center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }
}
