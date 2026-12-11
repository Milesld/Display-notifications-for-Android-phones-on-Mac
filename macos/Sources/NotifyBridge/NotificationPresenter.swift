import Foundation
import UserNotifications
import NotifyBridgeCore

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let autoLockCategoryIdentifier = "NotifyBridge.AutoLock"
    static let autoLockCancelActionIdentifier = "NotifyBridge.AutoLock.Cancel"
    private static let autoLockNotificationIdentifier = "notifybridge.autolock.warning"

    private(set) var authorizationGranted = false
    private(set) var permissionSummary = "通知权限：检查中…"
    var onAuthorizationChange: ((Bool) -> Void)?
    /// The auto-lock warning's "取消锁屏" action (or a normal click) cancels
    /// the pending timer. The AppDelegate connects this to AutoLockController.
    var onAutoLockCancel: (() -> Void)?
    /// A reminder's "完成" / "稍后 10 分钟" action, or a plain click to open
    /// the list. The ReminderCoordinator applies it.
    var onReminderAction: ((UUID, ReminderNotificationAction) -> Void)?

    private let deliveryLock = NSLock()
    private var recentDeliveries: [String: Date] = [:]
    /// A notification can arrive over BLE and LAN almost at once.
    /// The phone's stable id plus post time is identical on every path, so it
    /// is a reliable cross-transport dedupe key while still letting a genuine
    /// update (new post time) through.
    private var deliveredKeys: [String: Date] = [:]

    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let cancel = UNNotificationAction(
            identifier: Self.autoLockCancelActionIdentifier,
            title: "取消锁屏",
            options: []
        )
        let autoLockCategory = UNNotificationCategory(
            identifier: Self.autoLockCategoryIdentifier,
            actions: [cancel],
            intentIdentifiers: [],
            options: []
        )
        let done = UNNotificationAction(
            identifier: ReminderNotification.doneActionIdentifier,
            title: "完成",
            options: []
        )
        let snooze = UNNotificationAction(
            identifier: ReminderNotification.snoozeActionIdentifier,
            title: "稍后 10 分钟",
            options: []
        )
        let reminderCategory = UNNotificationCategory(
            identifier: ReminderNotification.categoryIdentifier,
            actions: [done, snooze],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([autoLockCategory, reminderCategory])
        refreshAuthorization()
    }

    func requestAuthorization() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                    if let error {
                        AppLogger.error("Notification authorization failed: \(error.localizedDescription)")
                    }
                    if !granted {
                        AppLogger.error("Notification authorization was not granted")
                    }
                    self.refreshAuthorization()
                }
            } else {
                self.apply(settings)
            }
        }
    }

    func refreshAuthorization() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            self?.apply(settings)
        }
    }

    func deliver(_ message: WireMessage, ignoringRules: Bool = false) {
        guard message.isNotification else { return }

        let appName = clean(message.app) ?? "手机通知"
        let sender = clean(message.title)
        let bodyText = clean(message.text) ?? "收到一条新通知"
        // The rule is looked up for every notification, so changing a setting
        // takes effect on the next message without restarting the app.
        let deliveryMode = ignoringRules
            ? NotificationDeliveryMode.banner
            : NotificationPreferences.mode(package: message.pkg, app: message.app)

        let content = UNMutableNotificationContent()
        content.title = sender ?? appName
        if let sender, sender != appName {
            content.subtitle = appName
        }
        content.body = String(bodyText.prefix(2_000))
        content.sound = deliveryMode == .silent ? nil : .default
        content.threadIdentifier = clean(message.pkg) ?? "notifybridge"
        if #available(macOS 12.0, *) {
            content.interruptionLevel = deliveryMode == .silent ? .passive : .active
        }
        var info: [String: Any] = ["source": "notifybridge", "delivery": deliveryMode.rawValue]
        if let app = message.app { info["app"] = app }
        if let pkg = message.pkg { info["package"] = pkg }
        if let time = message.time { info["phoneTime"] = time }
        content.userInfo = info

        let fallback = "notifybridge-\(UUID().uuidString)"
        let stableID = NotifyBridgeIdentity.stableNotificationIdentifier(clean(message.id))
        let identifier = stableID.map { String($0.prefix(200)) } ?? fallback

        // A notification update can produce two callbacks milliseconds apart.
        // The same stable identifier already replaces the old card; skip the
        // second banner so it doesn't alert twice.
        let fingerprint = "\(identifier)|\(content.title)|\(content.subtitle)|\(content.body)"
        if isRecentDuplicate(fingerprint) {
            AppLogger.info("Suppressed duplicate notification")
            return
        }
        let deliveryKey = "\(identifier)|\(message.time.map(String.init) ?? "-")"
        if isAlreadyDelivered(deliveryKey) {
            AppLogger.info("Suppressed cross-transport duplicate notification")
            return
        }

        NotificationCatalog.record(app: message.app, pkg: message.pkg)

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                AppLogger.error("Unable to deliver notification: \(error.localizedDescription)")
            }
        }
        AppLogger.info("Delivered notification (mode=\(deliveryMode.rawValue)) from app=\(message.app ?? "?") pkg=\(message.pkg ?? "?")")
    }

    func deliverTestNotification() {
        let message = WireMessage(
            type: "notification",
            id: "notifybridge-demo-\(UUID().uuidString)",
            app: "通知桥",
            pkg: "com.notifybridge.demo",
            title: "测试通知",
            text: "如果你看到这条横幅，说明 Mac 端通知已经可以正常显示。",
            time: Int64(Date().timeIntervalSince1970 * 1000),
            category: "msg"
        )
        deliver(message, ignoringRules: true)
    }

    /// Shows the countdown warning before the screen locks. The action button
    /// cancels the pending lock; the controller also removes it on reconnect.
    func showAutoLockWarning(seconds: Int) {
        guard seconds > 0 else { return }
        guard authorizationGranted else {
            AppLogger.error("Auto-lock warning not shown because notifications are not authorized")
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "手机已离开蓝牙范围"
        content.body = "约 \(seconds) 秒后锁定 Mac。如果你还在电脑前，请点「取消锁屏」。"
        content.sound = .default
        content.categoryIdentifier = Self.autoLockCategoryIdentifier
        content.threadIdentifier = "notifybridge.autolock"
        content.userInfo = ["source": "notifybridge.autolock"]

        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.autoLockNotificationIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.autoLockNotificationIdentifier])
        let request = UNNotificationRequest(
            identifier: Self.autoLockNotificationIdentifier,
            content: content,
            trigger: nil
        )
        center.add(request) { error in
            if let error {
                AppLogger.error("Unable to deliver auto-lock warning: \(error.localizedDescription)")
            }
        }
    }

    func clearAutoLockWarning() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.autoLockNotificationIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.autoLockNotificationIdentifier])
    }

    private func apply(_ settings: UNNotificationSettings) {
        let granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        let alertsEnabled = settings.alertSetting == .enabled
        let centerEnabled = settings.notificationCenterSetting == .enabled
        let styleText: String
        switch settings.alertStyle {
        case .banner:
            styleText = "横幅"
        case .alert:
            styleText = "提醒"
        case .none:
            styleText = "无"
        @unknown default:
            styleText = "未知"
        }

        let summary: String
        if granted && alertsEnabled {
            summary = "通知权限：已开启（\(styleText)）"
        } else if granted && centerEnabled {
            summary = "通知权限：仅通知中心（点此设置）"
        } else if granted {
            summary = "通知权限：已静音（点此设置）"
        } else {
            summary = "通知权限：未开启（点此设置）"
        }

        let settingsDescription = "auth=\(settings.authorizationStatus.rawValue) alert=\(settings.alertSetting.rawValue) style=\(settings.alertStyle.rawValue) center=\(settings.notificationCenterSetting.rawValue)"

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.permissionSummary != summary {
                AppLogger.info("Notification permission: \(summary) [\(settingsDescription)]")
            }
            self.permissionSummary = summary
            self.authorizationGranted = granted
            self.onAuthorizationChange?(granted)
        }
    }

    private func isAlreadyDelivered(_ key: String) -> Bool {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        let now = Date()
        deliveredKeys = deliveredKeys.filter { now.timeIntervalSince($0.value) < 24 * 60 * 60 }
        if let previous = deliveredKeys[key], now.timeIntervalSince(previous) < 24 * 60 * 60 {
            return true
        }
        deliveredKeys[key] = now
        if deliveredKeys.count > 1_000 {
            deliveredKeys = deliveredKeys.sorted { $0.value > $1.value }.prefix(500).reduce(into: [:]) { $0[$1.key] = $1.value }
        }
        return false
    }

    private func isRecentDuplicate(_ fingerprint: String) -> Bool {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        let now = Date()
        recentDeliveries = recentDeliveries.filter { now.timeIntervalSince($0.value) < 10 }
        if let previous = recentDeliveries[fingerprint], now.timeIntervalSince(previous) < 2 {
            return true
        }
        recentDeliveries[fingerprint] = now
        return false
    }

    private func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let delivery = notification.request.content.userInfo["delivery"] as? String
        if delivery == NotificationDeliveryMode.silent.rawValue {
            // Passive notifications stay in Notification Center. Returning
            // only .list also prevents a banner if the settings window happens
            // to be frontmost when a silent notification arrives.
            completionHandler([.list])
        } else if #available(macOS 11.0, *) {
            completionHandler([.banner, .sound])
        } else {
            completionHandler([.alert, .sound])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let request = response.notification.request
        if request.content.categoryIdentifier == ReminderNotification.categoryIdentifier {
            if let identifier = request.content.userInfo[ReminderNotification.reminderIDKey] as? String,
               let reminderID = UUID(uuidString: identifier) {
                let action: ReminderNotificationAction?
                switch response.actionIdentifier {
                case ReminderNotification.doneActionIdentifier:
                    action = .done
                case ReminderNotification.snoozeActionIdentifier:
                    action = .snooze
                case UNNotificationDefaultActionIdentifier:
                    action = .open
                default:
                    action = nil
                }
                if let action {
                    let name: String
                    switch action {
                    case .done: name = "完成"
                    case .snooze: name = "稍后 10 分钟"
                    case .open: name = "打开列表"
                    }
                    AppLogger.info("提醒操作：\(name)（\(request.content.title)）")
                    DispatchQueue.main.async { [weak self] in
                        self?.onReminderAction?(reminderID, action)
                    }
                }
            }
            completionHandler()
            return
        }

        if request.content.categoryIdentifier == Self.autoLockCategoryIdentifier {
            let action = response.actionIdentifier
            if action == Self.autoLockCancelActionIdentifier
                || action == UNNotificationDefaultActionIdentifier {
                DispatchQueue.main.async { [weak self] in
                    self?.onAutoLockCancel?()
                }
            }
        }
        completionHandler()
    }
}
