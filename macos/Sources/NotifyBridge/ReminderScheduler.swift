import Foundation
import UserNotifications
import NotifyBridgeCore

/// Turns the stored reminders into pending UNNotificationRequests.
///
/// The scheduler owns all reminder requests. It keeps the request
/// identifiers derived from the reminder UUID so an edit can replace the
/// old schedule without touching notifications owned by the phone bridge.
final class ReminderScheduler {
    private let center: UNUserNotificationCenter
    private let queue = DispatchQueue(label: "com.notifybridge.reminder-scheduler")
    private var generation = 0

    /// macOS does not document a pending-request limit. iOS allows 64; use a
    /// conservative cap and fall back to one request per reminder when the
    /// full repeated schedule would not fit.
    private var pendingLimit = 60

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    /// Replaces every pending reminder request with the schedule for the
    /// supplied reminders. Safe to call after every mutation, on wake, and
    /// after a time-zone or clock change.
    func reconcile(reminders: [Reminder]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.generation += 1
            let generation = self.generation
            self.center.getPendingNotificationRequests { [weak self] pending in
                guard let self else { return }
                self.queue.async {
                    guard generation == self.generation else { return }
                    self.apply(reminders: reminders, pending: pending)
                }
            }
        }
    }

    /// Adds a one-off snooze request without changing the base schedule.
    func scheduleSnooze(for reminder: Reminder, fireDate: Date) {
        queue.async { [weak self] in
            guard let self else { return }
            let interval = max(fireDate.timeIntervalSinceNow, 1)
            let identifier = self.snoozeIdentifier(for: reminder.id, fireDate: fireDate)
            let content = self.makeContent(for: reminder, subtitle: "提醒 · 稍后 10 分钟")
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
            self.center.getPendingNotificationRequests { [weak self] pending in
                guard let self else { return }
                let siblings = pending.filter { $0.identifier.hasPrefix(self.snoozePrefix(for: reminder.id)) }
                self.queue.async {
                    for old in siblings {
                        self.center.removePendingNotificationRequests(withIdentifiers: [old.identifier])
                    }
                    self.add(request)
                }
            }
        }
    }

    func cancelSnooze(for reminderID: UUID) {
        queue.async { [weak self] in
            guard let self else { return }
            let prefix = self.snoozePrefix(for: reminderID)
            self.center.getPendingNotificationRequests { pending in
                let identifiers = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
                guard !identifiers.isEmpty else { return }
                self.center.removePendingNotificationRequests(withIdentifiers: identifiers)
            }
        }
    }

    func cancelAll() {
        queue.async { [weak self] in
            guard let self else { return }
            self.center.getPendingNotificationRequests { pending in
                let identifiers = pending.map(\.identifier)
                    .filter { $0.hasPrefix(ReminderNotification.requestPrefix) }
                guard !identifiers.isEmpty else { return }
                self.center.removePendingNotificationRequests(withIdentifiers: identifiers)
            }
        }
    }

    // MARK: - Queue-confined work

    private func apply(reminders: [Reminder], pending: [UNNotificationRequest]) {
        let now = Date()
        let calendar = Calendar.current
        let desired = makeRequests(for: reminders, now: now, calendar: calendar)
        let foreignCount = pending.filter { !$0.identifier.hasPrefix(ReminderNotification.requestPrefix) }.count
        let requests: [UNNotificationRequest]
        if foreignCount + desired.count > pendingLimit {
            requests = nextOnlyRequests(for: reminders, now: now, calendar: calendar, limit: max(pendingLimit - foreignCount, 1))
        } else {
            requests = desired
        }

        let desiredIDs = Set(requests.map(\.identifier))
        let stale = pending.filter { request in
            guard request.identifier.hasPrefix(ReminderNotification.requestPrefix) else { return false }
            if isSnooze(request.identifier) {
                return !isSnoozeStillValid(request.identifier, reminders: reminders)
            }
            return !desiredIDs.contains(request.identifier)
        }.map(\.identifier)
        if !stale.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: stale)
        }
        for request in requests {
            add(request)
        }
        AppLogger.info("提醒排期：\(requests.count) 条待投递，清理 \(stale.count) 条（系统 pending \(pending.count) 条）")
    }

    private func makeRequests(for reminders: [Reminder], now: Date, calendar: Calendar) -> [UNNotificationRequest] {
        var requests: [UNNotificationRequest] = []
        for reminder in reminders {
            guard reminder.isEnabled else { continue }
            guard reminder.nextOccurrence(after: now, calendar: calendar) != nil else { continue }
            for spec in reminder.requestSpecs(calendar: calendar) {
                let identifier = baseIdentifier(for: reminder.id, suffix: spec.identifierSuffix)
                let content = makeContent(for: reminder)
                let trigger = UNCalendarNotificationTrigger(dateMatching: spec.dateComponents, repeats: spec.repeats)
                requests.append(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
            }
        }
        return requests
    }

    /// Used when the full repeated schedule would exceed the pending-request
    /// budget. Each reminder keeps exactly its next occurrence; the
    /// scheduler is re-run after that notification fires.
    private func nextOnlyRequests(for reminders: [Reminder], now: Date, calendar: Calendar, limit: Int) -> [UNNotificationRequest] {
        let upcoming: [(Reminder, Date)] = reminders.compactMap { reminder in
            guard reminder.isEnabled, let next = reminder.nextOccurrence(after: now, calendar: calendar) else { return nil }
            return (reminder, next)
        }.sorted { $0.1 < $1.1 }
        return upcoming.prefix(limit).map { reminder, next in
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: next)
            components.timeZone = calendar.timeZone
            let identifier = baseIdentifier(for: reminder.id, suffix: "next")
            let content = makeContent(for: reminder)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        }
    }

    private func add(_ request: UNNotificationRequest) {
        center.add(request) { error in
            if let error {
                AppLogger.error("提醒排期失败（\(request.identifier)）：\(error.localizedDescription)")
            }
        }
    }

    private func makeContent(for reminder: Reminder, subtitle: String? = nil) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let title = reminder.title.trimmingCharacters(in: .whitespacesAndNewlines)
        content.title = title.isEmpty ? "提醒" : title
        content.subtitle = subtitle ?? ReminderFormatting.notificationSubtitle(for: reminder)
        let note = reminder.note.trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = note.isEmpty ? "到点啦，别错过。" : note
        content.sound = reminder.soundEnabled ? .default : nil
        if #available(macOS 12.0, *) {
            // Silent reminders must not show a banner; `willPresent` is not
            // called while the menu-bar app is in the background, so the
            // interruption level is what actually keeps it in Notification
            // Center.
            content.interruptionLevel = reminder.soundEnabled ? .active : .passive
        }
        content.categoryIdentifier = ReminderNotification.categoryIdentifier
        let delivery = reminder.soundEnabled
            ? NotificationDeliveryMode.banner.rawValue
            : NotificationDeliveryMode.silent.rawValue
        content.userInfo = [
            ReminderNotification.reminderIDKey: reminder.id.uuidString,
            ReminderNotification.deliveryKey: delivery,
            ReminderNotification.sourceKey: ReminderNotification.sourceValue,
        ]
        return content
    }

    private func baseIdentifier(for reminderID: UUID, suffix: String) -> String {
        ReminderNotification.requestPrefix + reminderID.uuidString + "." + suffix
    }

    private func snoozePrefix(for reminderID: UUID) -> String {
        baseIdentifier(for: reminderID, suffix: "snooze.")
    }

    private func snoozeIdentifier(for reminderID: UUID, fireDate: Date) -> String {
        baseIdentifier(for: reminderID, suffix: "snooze.\(Int(fireDate.timeIntervalSince1970))")
    }

    private func isSnooze(_ identifier: String) -> Bool {
        identifier.contains(".snooze.")
    }

    private func reminderID(from identifier: String) -> UUID? {
        guard identifier.hasPrefix(ReminderNotification.requestPrefix) else { return nil }
        let rest = identifier.dropFirst(ReminderNotification.requestPrefix.count)
        let uuidString = rest.split(separator: ".").first.map(String.init) ?? ""
        return UUID(uuidString: uuidString)
    }

    private func isSnoozeStillValid(_ identifier: String, reminders: [Reminder]) -> Bool {
        guard let reminderID = reminderID(from: identifier) else { return false }
        return reminders.contains { $0.id == reminderID && $0.isEnabled }
    }
}
