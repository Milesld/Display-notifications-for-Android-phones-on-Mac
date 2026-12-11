import AppKit

/// Opens the Notifications pane in System Settings. The pane identifier
/// changed on recent macOS versions, so try the current one first and fall
/// back to the legacy identifier.
enum SystemSettings {
    @discardableResult
    static func openNotificationSettings() -> Bool {
        let identifiers = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications",
        ]
        for identifier in identifiers {
            guard let url = URL(string: identifier) else { continue }
            if NSWorkspace.shared.open(url) {
                return true
            }
        }
        return false
    }
}
