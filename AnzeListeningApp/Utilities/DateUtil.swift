import Foundation

enum DateUtil {
    /// 本地日历（避免 UTC 导致跨日错位）
    static var calendar: Calendar {
        var c = Calendar.current
        c.timeZone = .current
        return c
    }

    /// "yyyy-MM-dd" 本地日期键
    static func key(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }

    /// "yyyy-MM-dd" → Date（当天零点）
    static func date(fromKey key: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: key)
    }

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
        let f = DateFormatter()
        f.dateFormat = "EEE"
        f.locale = Locale(identifier: "zh_CN")
        let s = f.string(from: date)
        return s.replacingOccurrences(of: "星期", with: "")
    }

    static func friendlyDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: date)
    }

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
        let f = DateFormatter()
        f.dateFormat = "yyyy年M月"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: date)
    }

    /// 是否同一天
    static func isSameDay(_ a: Date, _ b: Date) -> Bool {
        key(a) == key(b)
    }
}
