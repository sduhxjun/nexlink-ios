import Foundation

/// 时间文案三口径（M7，逐规则移植安卓 `util/TimeFmt.kt`——2026-12-14 军拍板对齐 PC）：
///
/// | 场景 | 规则 |
/// |---|---|
/// | 会话列表 | 今天 HH:mm / 昨天 / 7 天内英文星期缩写（EEE, en_US）/ 更早 yyyy/MM/dd |
/// | 收藏列表·详情 | 今天 HH:mm / 昨天 HH:mm / 本年 MM-dd HH:mm / 跨年 yyyy-MM-dd HH:mm |
/// | 聊天气泡·分组 | 今天 HH:mm / 本年 MM-dd HH:mm / 跨年 yyyy-MM-dd HH:mm（**无**昨天分支） |
///
/// 星期缩写必须固定 en_US：PC Qt 本机解析为 en_US（渲染 "Fri"），
/// 若跟随设备 Locale 在中文环境会渲染 "周五"，三端对不上。
/// dayDiff 与安卓同款：先归零到当天 00:00 再逐日推进（防夏令时切换日算错一天）。
enum TimeFmt {

    /// 测试注入点（生产勿动）：nil = 用系统时区/当前时间
    static var testTimeZone: TimeZone?
    static var testNow: Int64?

    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        if let tz = testTimeZone { c.timeZone = tz }
        return c
    }

    private static func now() -> Int64 {
        testNow ?? Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func fmt(_ ts: Int64, _ pattern: String, locale: Locale? = nil) -> String {
        let f = DateFormatter()
        f.dateFormat = pattern
        f.locale = locale ?? Locale.current
        if let tz = testTimeZone { f.timeZone = tz }
        return f.string(from: Date(timeIntervalSince1970: Double(ts) / 1000))
    }

    private static let weekdayLocale = Locale(identifier: "en_US")   // PC Qt ddd 同口径

    /// 会话列表时间（对齐 PC `ConversationItemDelegate::formatTime`）
    static func convListTime(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        let d = dayDiff(ts, now())
        switch d {
        case 0: return fmt(ts, "HH:mm")
        case 1: return "昨天"
        case 2..<7: return fmt(ts, "EEE", locale: weekdayLocale)
        default: return fmt(ts, "yyyy/MM/dd")
        }
    }

    /// 收藏列表/详情时间（对齐 PC `FavoritePanel::formatTime`）
    static func favoriteTime(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        let n = now()
        let d = dayDiff(ts, n)
        if d == 0 { return "今天 " + fmt(ts, "HH:mm") }
        if d == 1 { return "昨天 " + fmt(ts, "HH:mm") }
        if yearOf(ts) == yearOf(n) { return fmt(ts, "MM-dd HH:mm") }
        return fmt(ts, "yyyy-MM-dd HH:mm")
    }

    /// 聊天气泡时间（对齐 PC `ChatWidget::createTimeDivider`）
    static func bubbleTime(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        let n = now()
        if dayDiff(ts, n) == 0 { return fmt(ts, "HH:mm") }
        if yearOf(ts) == yearOf(n) { return fmt(ts, "MM-dd HH:mm") }
        return fmt(ts, "yyyy-MM-dd HH:mm")
    }

    /// 消息分组时间标签（与气泡同口径）
    static func sectionLabel(_ ts: Int64) -> String { bubbleTime(ts) }

    static func yearOf(_ ts: Int64) -> Int {
        calendar.component(.year, from: Date(timeIntervalSince1970: Double(ts) / 1000))
    }

    /// 日历日差（from → to 过了几天）：归零到当天 00:00 再逐日推进，
    /// 避免「毫秒差 / 86400000」在夏令时切换日算错一天（安卓同款算法）。
    static func dayDiff(_ from: Int64, _ to: Int64) -> Int {
        let cal = calendar
        func midnight(_ ts: Int64) -> Date {
            cal.startOfDay(for: Date(timeIntervalSince1970: Double(ts) / 1000))
        }
        var cur = midnight(from)
        let target = midnight(to)
        var days = 0
        while cur < target && days < 4000 {
            cur = cal.date(byAdding: .day, value: 1, to: cur) ?? cur
            days += 1
        }
        while cur > target && days > -4000 {
            cur = cal.date(byAdding: .day, value: -1, to: cur) ?? cur
            days -= 1
        }
        return days
    }
}
