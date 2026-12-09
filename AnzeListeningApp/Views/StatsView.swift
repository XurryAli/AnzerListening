import SwiftUI
import SwiftData

struct StatsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Query private var events: [PlayEvent]
    @Query private var tracks: [Track]

    /// 近 7 天的时长（索引 0=6天前 … 6=今天）
    private var sevenDays: [(label: String, minutes: Int, isToday: Bool)] {
        let cal = DateUtil.calendar
        let today = DateUtil.startOfDay(Date())
        return (0..<7).map { offset in
            let date = cal.date(byAdding: .day, value: offset - 6, to: today)!
            let key = DateUtil.key(date)
            let seconds = events.filter { DateUtil.key($0.startAt) == key }
                .reduce(0) { $0 + $1.playedDuration }
            return (DateUtil.weekdayShort(date), Int(seconds / 60), offset == 6)
        }
    }

    private var weekTotal: Int { sevenDays.reduce(0) { $0 + $1.minutes } }
    private var streak: Int {
        var count = 0
        let cal = DateUtil.calendar
        var date = DateUtil.startOfDay(Date())
        while true {
            let key = DateUtil.key(date)
            let has = events.contains { DateUtil.key($0.startAt) == key }
            if !has { break }
            count += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: date) else { break }
            date = prev
        }
        return count
    }

    private var uniqueTracks: Int { Set(events.map { $0.trackID }).count }
    private var maxMinutes: Int { max(sevenDays.map { $0.minutes }.max() ?? 1, 1) }

    private var trackStats: [(title: String, count: Int, last: Date)] {
        let grouped = Dictionary(grouping: events) { $0.trackID }
        return grouped.compactMap { id, items in
            guard let track = tracks.first(where: { $0.id == id }),
                  let last = items.map({ $0.startAt }).max() else { return nil }
            return (track.title, items.count, last)
        }
        .sorted { $0.last > $1.last }
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    statHero
                    chartCard
                    badgeRow
                    trackStatsCard
                }
                .padding(20)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
            }
            .background(Palette.appBg.ignoresSafeArea())
            .navigationTitle("成就")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").foregroundStyle(Palette.textSub)
                    }
                }
            }
        }
    }

    private var statHero: some View {
        VStack(alignment: .leading, spacing: 8) {
            FitText(text: "本周累计听力", font: .system(size: 12), color: .white.opacity(0.85))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                FitText(text: "\(weekTotal)", font: .system(size: 42, weight: .heavy),
                        color: .white, monospaced: true)
                FitText(text: "分钟", font: .system(size: 16, weight: .semibold), color: .white.opacity(0.9))
            }
            HStack(spacing: 20) {
                HStack(spacing: 4) {
                    Text("🏅").font(.system(size: 14))
                    FitText(text: "\(streak) 天连续", font: .system(size: 12, weight: .semibold), color: .white)
                }
                HStack(spacing: 4) {
                    Text("🎵").font(.system(size: 14))
                    FitText(text: "\(uniqueTracks) 首听过", font: .system(size: 12, weight: .semibold), color: .white)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(LinearGradient(colors: [Palette.primary, Palette.primaryDark],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 4)
    }

    private var chartCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                FitText(text: "近 7 天", font: .system(size: 14, weight: .bold))
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(sevenDays, id: \.label) { day in
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(day.isToday ? Palette.primary : Palette.primary.opacity(0.22))
                                .frame(height: max(CGFloat(day.minutes) / CGFloat(maxMinutes) * 100, 6))
                            FitText(text: day.label, font: .system(size: 10), color: Palette.textSub,
                                    alignment: .center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 130)
            }
        }
    }

    private var trackStatsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                FitText(text: "每首听过几次", font: .system(size: 14, weight: .bold))
                if trackStats.isEmpty {
                    FitText(text: "听完一首后这里会记录下来", font: .system(size: 12), color: Palette.textSub)
                        .frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    ForEach(Array(trackStats.prefix(8).enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            Image(systemName: "music.note").font(.system(size: 12)).foregroundStyle(Palette.mintDark)
                            FitText(text: item.title, font: .system(size: 12, weight: .semibold), lines: 1)
                            Spacer(minLength: 4)
                            FitText(text: "\(item.count) 次", font: .system(size: 11, weight: .bold), color: Palette.primary)
                            FitText(text: DateUtil.friendlyDate(item.last), font: .system(size: 10), color: Palette.textSub)
                        }
                    }
                }
            }
        }
    }

    private var badgeRow: some View {
        HStack(spacing: 10) {
            badge(emoji: "🌟", value: "\(streak)", label: "连续天数")
            badge(emoji: "🔁", value: "\(totalRepeats)", label: "复读次数")
            badge(emoji: "🏆", value: "\(earnedBadges)", label: "本周徽章")
        }
    }

    private func badge(emoji: String, value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(emoji).font(.system(size: 26))
            FitText(text: value, font: .system(size: 16, weight: .heavy), monospaced: true)
            FitText(text: label, font: .system(size: 11), color: Palette.textSub, alignment: .center)
        }
        .frame(maxWidth: .infinity, minHeight: 96)
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var totalRepeats: Int { events.reduce(0) { $0 + $1.abRepeatCount } }
    private var earnedBadges: Int {
        var count = 0
        if weekTotal >= 60 { count += 1 }
        if streak >= 3 { count += 1 }
        if uniqueTracks >= 5 { count += 1 }
        return count
    }
}
