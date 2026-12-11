import Foundation
import NotifyBridgeCore

/// User-facing strings for reminders. Kept in the app target so the Core
/// model and its scheduling rules stay free of presentation choices.
enum ReminderFormatting {
    static let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    static func weekdayName(_ weekday: Int) -> String {
        guard (1...7).contains(weekday) else { return "" }
        return weekdayNames[weekday - 1]
    }

    static func timeString(hour: Int?, minute: Int?) -> String {
        guard let hour, let minute else { return "--:--" }
        return String(format: "%02d:%02d", hour, minute)
    }

    static func timeString(for reminder: Reminder, calendar: Calendar = .current) -> String {
        if reminder.kind == .once, let date = reminder.date {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return timeString(hour: parts.hour, minute: parts.minute)
        }
        return timeString(hour: reminder.hour, minute: reminder.minute)
    }

    static func recurrenceLabel(for reminder: Reminder) -> String {
        switch reminder.kind {
        case .once:
            return "不重复"
        case .daily:
            return "每天"
        case .weekdays:
            return "工作日"
        case .weekly:
            let days = reminder.effectiveWeekdays
            if days.count == 7 { return "每天" }
            if days == [2, 3, 4, 5, 6] { return "工作日" }
            return "每周" + days.map(weekdayName).joined(separator: "、")
        case .monthly:
            return "每月\(reminder.dayOfMonth ?? 1)日"
        case .yearly:
            return "每年\(reminder.month ?? 1)月\(reminder.dayOfMonth ?? 1)日"
        }
    }

    static func dayLabel(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInTomorrow(date) { return "明天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let startNow = calendar.startOfDay(for: now)
        let startDate = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: startNow, to: startDate).day ?? 0
        if (2...6).contains(days) {
            return weekdayName(calendar.component(.weekday, from: date))
        }
        let parts = calendar.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 1)月\(parts.day ?? 1)日"
    }

    static func scheduleLabel(for reminder: Reminder, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = timeString(for: reminder, calendar: calendar)
        if reminder.kind == .once, let date = reminder.date {
            return "\(dayLabel(for: date, now: now, calendar: calendar)) \(time)"
        }
        return "\(recurrenceLabel(for: reminder)) \(time)"
    }

    /// "今天 12:30 排期会" for the menu-bar item. The title is shortened so
    /// a long reminder cannot make the status menu unreasonably wide.
    static func menuLabel(for reminder: Reminder, next: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let trimmed = reminder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let short = trimmed.count > 14 ? String(trimmed.prefix(14)) + "…" : trimmed
        let time = timeString(for: reminder, calendar: calendar)
        let day = dayLabel(for: next, now: now, calendar: calendar)
        return short.isEmpty ? "\(day) \(time)" : "\(day) \(time) \(short)"
    }

    static func notificationSubtitle(for reminder: Reminder) -> String {
        if reminder.kind == .once {
            return "提醒 · \(scheduleLabel(for: reminder))"
        }
        return "提醒 · \(recurrenceLabel(for: reminder)) \(timeString(for: reminder))"
    }
}
