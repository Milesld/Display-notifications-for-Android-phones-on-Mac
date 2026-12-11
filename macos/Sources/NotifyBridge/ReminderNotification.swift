import Foundation

/// Shared identifiers between the presenter, the scheduler and the UI.
enum ReminderNotification {
    static let categoryIdentifier = "NotifyBridge.Reminder"
    static let doneActionIdentifier = "NotifyBridge.Reminder.Done"
    static let snoozeActionIdentifier = "NotifyBridge.Reminder.Snooze"
    static let requestPrefix = "notifybridge.reminder."
    static let deliveryKey = "delivery"
    static let reminderIDKey = "reminderID"
    static let sourceKey = "source"
    static let sourceValue = "notifybridge.reminder"
    /// Snooze from a notification action. This is intentionally not user
    /// configurable in v1.
    static let snoozeInterval: TimeInterval = 10 * 60
}

/// The action chosen on a reminder notification. A normal click opens the
/// reminder list and selects the reminder.
enum ReminderNotificationAction {
    case done
    case snooze
    case open
}
