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
}
