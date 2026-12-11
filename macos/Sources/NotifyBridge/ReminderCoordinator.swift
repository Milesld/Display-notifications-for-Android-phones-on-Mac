import AppKit
import NotifyBridgeCore

/// Owns the reminder window, the store and the scheduler. AppDelegate only
/// wires menu items to this object, mirroring AutoLockController.
final class ReminderCoordinator: NSObject, NSWindowDelegate {
    private let store: ReminderStore
    private let scheduler: ReminderScheduler
    private let presenter: NotificationPresenter
    private var windowController: ReminderWindowController?
    private var refreshTimer: Timer?

    /// Called on the main queue when the menu-bar text may have changed.
    var onNextReminderChange: (() -> Void)?

    init(store: ReminderStore, scheduler: ReminderScheduler, presenter: NotificationPresenter) {
        self.store = store
        self.scheduler = scheduler
        self.presenter = presenter
        super.init()
    }

    func start() {
        store.onChange = { [weak self] in
            self?.handleStoreChange()
        }
        presenter.onReminderAction = { [weak self] id, action in
            self?.handleNotificationAction(id: id, action: action)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemTimeChanged),
            name: .NSSystemTimeZoneDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(systemTimeChanged),
            name: .NSSystemClockDidChange,
            object: nil
        )
        reconcile()
    }

    func stop() {
        store.onChange = nil
        presenter.onReminderAction = nil
        stopRefreshTimer()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        // Pending reminders are deliberately left in the system: macOS
        // delivers them while NotifyBridge is not running, just like any
        // other local notification. The next launch reconciles stale ones.
    }

    // MARK: - Menu state

    var allPaused: Bool {
        let reminders = store.reminders
        return !reminders.isEmpty && reminders.allSatisfy { !$0.isEnabled }
    }

    var hasReminders: Bool {
        !store.reminders.isEmpty
    }

    var nextReminderLabel: String? {
        let now = Date()
        let calendar = Calendar.current
        let next = store.reminders.compactMap { reminder -> (Reminder, Date)? in
            guard reminder.isEnabled, let date = reminder.nextOccurrence(after: now, calendar: calendar) else { return nil }
            return (reminder, date)
        }.min { $0.1 < $1.1 }
        guard let (reminder, date) = next else { return nil }
        return ReminderFormatting.menuLabel(for: reminder, next: date)
    }

    // MARK: - Actions

    func showWindow() {
        let controller = ensureWindowController()
        controller.reload(dataSource: makeDataSource())
        controller.present()
        startRefreshTimer()
    }

    func newReminder(prefilledDate: Date? = nil) {
        let controller = ensureWindowController()
        controller.reload(dataSource: makeDataSource())
        controller.present()
        let start = prefilledDate ?? Date().addingTimeInterval(3600)
        let reminder = Reminder(title: "", kind: .once, date: start)
        controller.presentEditor(for: reminder, isNew: true)
    }

    func toggleAll() {
        let enable = allPaused
        let ids = Set(store.reminders.map(\.id))
        store.setAllEnabled(enable, ids: ids)
        if !enable {
            scheduler.cancelAll()
        }
    }

    func authorizationDidChange() {
        reconcile()
        windowController?.reload(dataSource: makeDataSource())
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        // A reminder may have fired while the window was in the background, so
        // re-derive the sections (an expired one-shot moves to 已过期).
        refreshWindow()
        startRefreshTimer()
    }

    func windowWillClose(_ notification: Notification) {
        stopRefreshTimer()
        DispatchQueue.main.async { [weak self] in
            self?.onNextReminderChange?()
        }
    }

    /// Keeps 「即将到来」/「已过期」 honest while the window stays open: a fired
    /// one-shot only leaves the upcoming list on the next reload.
    private func startRefreshTimer() {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, self.windowController?.window?.isVisible == true else { return }
            self.refreshWindow()
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func refreshWindow() {
        windowController?.reload(dataSource: makeDataSource())
        onNextReminderChange?()
    }

    // MARK: - Window

    private func ensureWindowController() -> ReminderWindowController {
        if let windowController { return windowController }
        let controller = ReminderWindowController()
        controller.onSave = { [weak self] reminder, isNew in
            self?.save(reminder, isNew: isNew)
        }
        controller.onDelete = { [weak self] reminder in
            self?.delete(reminder)
        }
        controller.onToggleEnabled = { [weak self] reminder, enabled in
            self?.setEnabled(reminder, enabled: enabled)
        }
        controller.onEdit = { [weak self] reminder in
            self?.presentEditor(for: reminder)
        }
        controller.onNewReminder = { [weak self] in
            self?.newReminder()
        }
        controller.onOpenNotificationSettings = { [weak self] in
            guard !SystemSettings.openNotificationSettings() else { return }
            self?.alert(title: "无法打开设置", message: "请手动打开系统设置 > 通知 > 通知桥。")
        }
        controller.window?.delegate = self
        windowController = controller
        return controller
    }

    private func presentEditor(for reminder: Reminder) {
        ensureWindowController().presentEditor(for: reminder, isNew: false)
    }

    // MARK: - Mutations

    private func save(_ reminder: Reminder, isNew: Bool) {
        if isNew {
            store.add(reminder)
        } else {
            store.update(reminder)
        }
        reconcile()
        windowController?.reload(dataSource: makeDataSource())
    }

    private func delete(_ reminder: Reminder) {
        scheduler.cancelSnooze(for: reminder.id)
        store.delete(id: reminder.id)
    }

    private func setEnabled(_ reminder: Reminder, enabled: Bool) {
        if !enabled {
            scheduler.cancelSnooze(for: reminder.id)
        }
        store.setEnabled(enabled, for: reminder.id)
    }

    private func reconcile() {
        scheduler.reconcile(reminders: store.reminders)
    }

    private func handleStoreChange() {
        reconcile()
        windowController?.reload(dataSource: makeDataSource())
        onNextReminderChange?()
    }

    private func handleNotificationAction(id: UUID, action: ReminderNotificationAction) {
        switch action {
        case .done:
            scheduler.cancelSnooze(for: id)
            store.markDone(id: id, at: Date())
            reconcile()
            if let controller = windowController {
                controller.reload(dataSource: makeDataSource())
                controller.selectReminder(id: id)
            }
        case .snooze:
            guard let reminder = store.reminders.first(where: { $0.id == id }) else { return }
            scheduler.scheduleSnooze(for: reminder, fireDate: Date().addingTimeInterval(ReminderNotification.snoozeInterval))
            reconcile()
            windowController?.reload(dataSource: makeDataSource())
        case .open:
            showWindow()
            windowController?.selectReminder(id: id)
        }
    }

    // MARK: - Workspace notifications

    @objc private func workspaceDidWake() {
        reconcile()
        windowController?.reload(dataSource: makeDataSource())
    }

    @objc private func systemTimeChanged() {
        reconcile()
        windowController?.reload(dataSource: makeDataSource())
    }

    // MARK: - Data source

    private func makeDataSource() -> ReminderListDataSource {
        let now = Date()
        let calendar = Calendar.current
        var upcoming: [ReminderRow] = []
        var paused: [ReminderRow] = []
        var expired: [ReminderRow] = []

        for reminder in store.reminders {
            let next = reminder.nextOccurrence(after: now, calendar: calendar)
            let row = ReminderRow(reminder: reminder, next: next)
            if reminder.isEnabled {
                if next != nil {
                    upcoming.append(row)
                } else {
                    expired.append(row)
                }
            } else if reminder.kind == .once, let date = reminder.date, date <= now {
                expired.append(row)
            } else {
                paused.append(row)
            }
        }

        upcoming.sort { lhs, rhs in
            guard let l = lhs.next, let r = rhs.next else { return false }
            return l < r
        }
        paused.sort { lhs, rhs in
            if let l = lhs.next, let r = rhs.next { return l < r }
            return lhs.reminder.createdAt < rhs.reminder.createdAt
        }
        expired.sort { lhs, rhs in
            let l = lhs.reminder.date ?? lhs.reminder.lastFiredAt ?? lhs.reminder.createdAt
            let r = rhs.reminder.date ?? rhs.reminder.lastFiredAt ?? rhs.reminder.createdAt
            return l > r
        }

        let sections = [
            ReminderSection(title: "即将到来", rows: upcoming),
            ReminderSection(title: "已暂停", rows: paused),
            ReminderSection(title: "已过期", rows: expired),
        ]
        return ReminderListDataSource(sections: sections, permissionSummary: presenter.permissionSummary)
    }

    private func alert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
