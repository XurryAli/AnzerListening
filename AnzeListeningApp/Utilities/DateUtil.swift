import Foundation

enum DateUtil {
    /// 本地日历（避免 UTC 导致跨日错位）
    static var calendar: Calendar {
        var c = Calendar.current
        c.timeZone = .current
        return c
    }

    /// "yyyy-MM-dd" 本地日期键
    ///
    /// 这里**不再每次 new 一个 DateFormatter**：成就页一屏要按天聚合几千条播放事件，
    /// 而 DateFormatter 的初始化是 10µs 级别的开销，叠起来就是肉眼可见的"点进去要等一下"。
    /// 改成日历分量 + 手动补零：零对象分配，而且天生线程安全（可以在后台线程里算）。
    static func key(_ date: Date = Date()) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let y = c.year ?? 2000
        let m = c.month ?? 1
        let d = c.day ?? 1
        let mm = m < 10 ? "0\(m)" : "\(m)"
        let dd = d < 10 ? "0\(d)" : "\(d)"
        return "\(y)-\(mm)-\(dd)"
    }

    /// "yyyy-MM-dd" → Date（当天零点）
    static func date(fromKey key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        return calendar.date(from: comps)
    }

    /// 日期序号：以 2001-01-01 为第 0 天的自然日偏移。
    /// 统计"连续天数""热力图"只需要整数比较，比字符串 key 快得多。
    static func dayIndex(_ date: Date) -> Int {
        daysBetween(anchorDate, date)
    }

    private static let anchorDate = Date(timeIntervalSinceReferenceDate: 0)

    /// 某日期的零点
    static func startOfDay(_ date: Date) -> Date {
        calendar.startOfDay(for: date)
    }

    /// date + N 天（自然日，零点对齐）
    static func addingDays(_ n: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: n, to: startOfDay(date)) ?? date
    }

    /// 两个日期相差的自然日数（忽略时分秒）
    static func daysBetween(_ from: Date, _ to: Date) -> Int {
        let a = startOfDay(from)
        let b = startOfDay(to)
        return calendar.dateComponents([.day], from: a, to: b).day ?? 0
    }

    /// 计划第 N 天对应的日期（dayIndex 从 1 开始；第 1 天 = startDate）
    static func dateForDay(_ dayIndex: Int, startDate: Date) -> Date {
        addingDays(dayIndex - 1, to: startDate)
    }

    /// 今天的星期短字（一/二/...）
    static func weekdayShort(_ date: Date = Date()) -> String {
        let s = weekdayFormatter.string(from: date)
        return s.replacingOccurrences(of: "星期", with: "")
    }

    static func friendlyDate(_ date: Date) -> String {
        friendlyFormatter.string(from: date)
    }

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    private static let friendlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    private static let yearMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy年M月"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    /// mm:ss
    static func timeString(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 分钟展示
    static func minutesText(_ seconds: TimeInterval) -> String {
        "\(Int(seconds / 60))"
    }

    /// 当前月第一天
    static func startOfMonth(_ date: Date = Date()) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: comps) ?? startOfDay(date)
    }

    /// date 所在周的周日（一周从周日开始，与参考图一致）
    static func startOfWeek(_ date: Date = Date()) -> Date {
        let comps = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return calendar.date(from: comps) ?? startOfDay(date)
    }

    /// 一周 7 天（周日→周六）
    static func weekDates(around date: Date = Date()) -> [Date] {
        let start = startOfWeek(date)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// 月视图的完整日期网格（周一列对齐的 42 格或按需），返回非 nil 的日期
    static func monthDates(around date: Date = Date()) -> [Date?] {
        let first = startOfMonth(date)
        let weekday = calendar.component(.weekday, from: first) // 1=周日
        let leading = weekday - 1
        guard let range = calendar.range(of: .day, in: .month, for: first) else { return [] }
        var cells: [Date?] = Array(repeating: nil, count: leading)
        for day in range {
            cells.append(calendar.date(byAdding: .day, value: day - 1, to: first))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    /// 年月标题，如「2026年12月」
    static func yearMonthText(_ date: Date = Date()) -> String {
        yearMonthFormatter.string(from: date)
    }

    /// 是否同一天
    static func isSameDay(_ a: Date, _ b: Date) -> Bool {
        key(a) == key(b)
    }
}
