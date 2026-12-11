import Foundation

/// A reminder stored only on this Mac.
///
/// The type deliberately has no dependency on UserNotifications: the date
/// math and the mapping to notification requests are pure and covered by
/// ProtocolSelfTest. The app target turns the specs into UN requests.
public struct Reminder: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable, CaseIterable {
        case once
        case daily
        case weekdays
        case weekly
        case monthly
        case yearly
    }

    public var id: UUID
    public var title: String
    public var note: String
    public var kind: Kind
    /// Absolute fire time for `.once`; nil for repeating reminders.
    public var date: Date?
    /// Wall-clock time for repeating reminders (0...23 / 0...59).
    public var hour: Int?
    public var minute: Int?
    /// Weekly only. Calendar weekday numbers: 1 = Sunday ... 7 = Saturday.
    public var weekdays: [Int]
    /// Monthly/yearly day of month (1...31).
    public var dayOfMonth: Int?
    /// Yearly month (1...12).
    public var month: Int?
    public var soundEnabled: Bool
    public var isEnabled: Bool
    public var createdAt: Date
    public var lastFiredAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        note: String = "",
        kind: Kind = .once,
        date: Date? = nil,
        hour: Int? = nil,
        minute: Int? = nil,
        weekdays: [Int] = [],
        dayOfMonth: Int? = nil,
        month: Int? = nil,
        soundEnabled: Bool = true,
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        lastFiredAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.note = note
        self.kind = kind
        self.date = date
        self.hour = hour
        self.minute = minute
        self.weekdays = weekdays
        self.dayOfMonth = dayOfMonth
        self.month = month
        self.soundEnabled = soundEnabled
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.lastFiredAt = lastFiredAt
    }

    /// Weekdays active for the daily/weekday/weekly kinds.
    public var effectiveWeekdays: [Int] {
        switch kind {
        case .daily:
            return Array(1...7)
        case .weekdays:
            return [2, 3, 4, 5, 6]
        case .weekly:
            return Array(Set(weekdays.filter { (1...7).contains($0) })).sorted()
        case .once, .monthly, .yearly:
            return []
        }
    }

    /// The next time this reminder should fire strictly after `now`.
    ///
    /// Monthly/yearly dates that do not exist in a month/year are skipped:
    /// e.g. day 31 is skipped in February, and Feb 29 is skipped in non-leap
    /// years. The editor shows this rule next to the date controls.
    public func nextOccurrence(after now: Date, calendar: Calendar = .current) -> Date? {
        switch kind {
        case .once:
            guard let date, date > now else { return nil }
            return date

        case .daily, .weekdays, .weekly:
            guard let hour, let minute, isValidTime(hour: hour, minute: minute) else { return nil }
            let days = effectiveWeekdays
            guard !days.isEmpty else { return nil }
            let start = calendar.startOfDay(for: now)
            for offset in 0...7 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                      days.contains(calendar.component(.weekday, from: day)),
                      let candidate = calendar.date(
                          bySettingHour: hour,
                          minute: minute,
                          second: 0,
                          of: day
                      ),
                      candidate > now
                else { continue }
                return candidate
            }
            return nil

        case .monthly:
            guard let day = dayOfMonth, (1...31).contains(day),
                  let hour, let minute, isValidTime(hour: hour, minute: minute)
            else { return nil }
            let parts = calendar.dateComponents([.year, .month], from: now)
            var startComponents = DateComponents()
            startComponents.year = parts.year
            startComponents.month = parts.month
            startComponents.day = 1
            guard let firstOfMonth = calendar.date(from: startComponents) else { return nil }
            for offset in 0...13 {
                guard let monthStart = calendar.date(byAdding: .month, value: offset, to: firstOfMonth),
                      let range = calendar.range(of: .day, in: .month, for: monthStart),
                      range.contains(day)
                else { continue }
                var components = calendar.dateComponents([.year, .month], from: monthStart)
                components.day = day
                components.hour = hour
                components.minute = minute
                components.second = 0
                guard let candidate = calendar.date(from: components), candidate > now else { continue }
                return candidate
            }
            return nil

        case .yearly:
            guard let month, (1...12).contains(month),
                  let day = dayOfMonth, (1...31).contains(day),
                  let hour, let minute, isValidTime(hour: hour, minute: minute)
            else { return nil }
            let year = calendar.component(.year, from: now)
            for offset in 0...8 {
                var components = DateComponents()
                components.year = year + offset
                components.month = month
                components.day = 1
                guard let monthStart = calendar.date(from: components),
                      let range = calendar.range(of: .day, in: .month, for: monthStart),
                      range.contains(day)
                else { continue }
                components.day = day
                components.hour = hour
                components.minute = minute
                components.second = 0
                guard let candidate = calendar.date(from: components), candidate > now else { continue }
                return candidate
            }
            return nil
        }
    }

    /// The notification requests that should exist for an enabled reminder.
    /// Daily reminders use one request; weekdays use five; weekly uses one
    /// per selected day. Monthly/yearly use one repeating request.
    public func requestSpecs(calendar: Calendar = .current) -> [ReminderRequestSpec] {
        switch kind {
        case .once:
            guard let date else { return [] }
            var components = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: date
            )
            // A one-shot is an absolute instant. Carrying the current time
            // zone keeps that instant stable if the Mac later changes zones.
            components.timeZone = calendar.timeZone
            return [ReminderRequestSpec(
                identifierSuffix: "once",
                dateComponents: components,
                repeats: false
            )]

        case .daily:
            guard let hour, let minute, isValidTime(hour: hour, minute: minute) else { return [] }
            return [dailySpec(hour: hour, minute: minute)]

        case .weekdays, .weekly:
            guard let hour, let minute, isValidTime(hour: hour, minute: minute) else { return [] }
            let days = effectiveWeekdays
            guard !days.isEmpty else { return [] }
            if days.count == 7 {
                return [dailySpec(hour: hour, minute: minute)]
            }
            return days.map { day in
                var components = DateComponents()
                components.weekday = day
                components.hour = hour
                components.minute = minute
                return ReminderRequestSpec(
                    identifierSuffix: "w\(day)",
                    dateComponents: components,
                    repeats: true
                )
            }

        case .monthly:
            guard let day = dayOfMonth, (1...31).contains(day),
                  let hour, let minute, isValidTime(hour: hour, minute: minute)
            else { return [] }
            var components = DateComponents()
            components.day = day
            components.hour = hour
            components.minute = minute
            return [ReminderRequestSpec(
                identifierSuffix: "monthly",
                dateComponents: components,
                repeats: true
            )]

        case .yearly:
            guard let month, (1...12).contains(month),
                  let day = dayOfMonth, (1...31).contains(day),
                  let hour, let minute, isValidTime(hour: hour, minute: minute)
            else { return [] }
            var components = DateComponents()
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            return [ReminderRequestSpec(
                identifierSuffix: "yearly",
                dateComponents: components,
                repeats: true
            )]
        }
    }

    /// A past one-shot. Repeating reminders never expire.
    public func isExpired(at now: Date) -> Bool {
        guard kind == .once, let date else { return false }
        return date <= now
    }

    private func dailySpec(hour: Int, minute: Int) -> ReminderRequestSpec {
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        return ReminderRequestSpec(
            identifierSuffix: "daily",
            dateComponents: components,
            repeats: true
        )
    }

    private func isValidTime(hour: Int, minute: Int) -> Bool {
        (0...23).contains(hour) && (0...59).contains(minute)
    }
}

public struct ReminderRequestSpec: Equatable {
    public let identifierSuffix: String
    public let dateComponents: DateComponents
    public let repeats: Bool

    public init(identifierSuffix: String, dateComponents: DateComponents, repeats: Bool) {
        self.identifierSuffix = identifierSuffix
        self.dateComponents = dateComponents
        self.repeats = repeats
    }
}
