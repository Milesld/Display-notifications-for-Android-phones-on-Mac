import AppKit
import NotifyBridgeCore

struct ReminderRow {
    let reminder: Reminder
    let next: Date?
}

struct ReminderSection {
    let title: String
    let rows: [ReminderRow]
}

struct ReminderListDataSource {
    let sections: [ReminderSection]
    var permissionSummary: String
}

/// The reminder list window: upcoming, paused and expired sections in one
/// programmatic AppKit table, styled like NotificationRulesWindowController.
final class ReminderWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var onSave: ((Reminder, Bool) -> Void)?
    var onDelete: ((Reminder) -> Void)?
    var onToggleEnabled: ((Reminder, Bool) -> Void)?
    var onEdit: ((Reminder) -> Void)?
    var onNewReminder: (() -> Void)?
    var onOpenNotificationSettings: (() -> Void)?

    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "还没有提醒\n点右上角「新建提醒」创建第一条")
    private let permissionLabel = NSTextField(labelWithString: "通知权限：检查中…")
    private let permissionDot = NSView()
    private var tableHeightConstraint: NSLayoutConstraint!
    private var editor: ReminderEditorWindowController?

    private var dataSource = ReminderListDataSource(sections: [], permissionSummary: "通知权限：检查中…")

    private enum Item {
        case header(String)
        case row(ReminderRow, Int, Int)
    }

    private var items: [Item] = []

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "提醒"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 420)
        window.center()
        super.init(window: window)
        window.setFrameAutosaveName("NotifyBridge.Reminders")
        buildContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func reload(dataSource: ReminderListDataSource) {
        self.dataSource = dataSource
        items = []
        for (sectionIndex, section) in dataSource.sections.enumerated() where !section.rows.isEmpty {
            items.append(.header(section.title))
            for (rowIndex, row) in section.rows.enumerated() {
                items.append(.row(row, sectionIndex, rowIndex))
            }
        }
        tableView.reloadData()
        let headerCount = items.reduce(0) { total, item in
            if case .header = item { return total + 1 }
            return total
        }
        let rowCount = items.count - headerCount
        tableHeightConstraint.constant = max(CGFloat(headerCount) * 26 + CGFloat(rowCount) * 58, 1)
        scrollView.isHidden = rowCount == 0
        emptyLabel.isHidden = rowCount > 0
        updatePermissionFooter()
    }

    func selectReminder(id: UUID) {
        guard let index = items.firstIndex(where: { item in
            if case .row(let row, _, _) = item { return row.reminder.id == id }
            return false
        }) else { return }
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
    }

    func presentEditor(for reminder: Reminder, isNew: Bool) {
        let editor = ReminderEditorWindowController(reminder: reminder, isNew: isNew)
        editor.onSave = { [weak self] reminder, isNew in
            self?.onSave?(reminder, isNew)
        }
        self.editor = editor
        editor.present(over: window)
    }

    // MARK: - Build

    private func buildContent() {
        guard let contentView = window?.contentView else { return }

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        let noteLabel = NSTextField(labelWithString: "只保存在这台 Mac 上，不依赖手机连接")
        noteLabel.font = NSFont.systemFont(ofSize: 12)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.translatesAutoresizingMaskIntoConstraints = false

        let newButton = NSButton(title: "＋ 新建提醒", target: self, action: #selector(createReminder))
        newButton.bezelStyle = .rounded
        newButton.bezelColor = .controlAccentColor
        newButton.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        newButton.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(noteLabel)
        header.addSubview(newButton)

        let headerSeparator = NSBox()
        headerSeparator.boxType = .separator
        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerSeparator)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 58
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked)
        tableView.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        tableHeightConstraint = tableView.heightAnchor.constraint(equalToConstant: 1)

        emptyLabel.alignment = .center
        emptyLabel.font = NSFont.systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false

        let footerSeparator = NSBox()
        footerSeparator.boxType = .separator
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false

        permissionDot.wantsLayer = true
        permissionDot.layer?.cornerRadius = 3
        permissionDot.layer?.backgroundColor = NSColor.systemGray.cgColor
        permissionDot.translatesAutoresizingMaskIntoConstraints = false

        permissionLabel.font = NSFont.systemFont(ofSize: 11)
        permissionLabel.textColor = .secondaryLabelColor
        permissionLabel.lineBreakMode = .byTruncatingTail
        permissionLabel.translatesAutoresizingMaskIntoConstraints = false

        let settingsButton = NSButton(title: "通知设置…", target: self, action: #selector(openNotificationSettings))
        settingsButton.isBordered = false
        settingsButton.font = NSFont.systemFont(ofSize: 11)
        settingsButton.attributedTitle = NSAttributedString(
            string: "通知设置…",
            attributes: [
                .foregroundColor: NSColor.controlAccentColor,
                .font: NSFont.systemFont(ofSize: 11),
            ]
        )
        settingsButton.translatesAutoresizingMaskIntoConstraints = false

        footer.addSubview(footerSeparator)
        footer.addSubview(permissionDot)
        footer.addSubview(permissionLabel)
        footer.addSubview(settingsButton)

        contentView.addSubview(header)
        contentView.addSubview(scrollView)
        contentView.addSubview(emptyLabel)
        contentView.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: contentView.topAnchor),
            header.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),

            noteLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 18),
            noteLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            newButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -18),
            newButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerSeparator.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),

            tableView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            tableHeightConstraint,

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            footer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 40),

            footerSeparator.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footerSeparator.topAnchor.constraint(equalTo: footer.topAnchor),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),

            permissionDot.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 18),
            permissionDot.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            permissionDot.widthAnchor.constraint(equalToConstant: 6),
            permissionDot.heightAnchor.constraint(equalToConstant: 6),

            permissionLabel.leadingAnchor.constraint(equalTo: permissionDot.trailingAnchor, constant: 6),
            permissionLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            permissionLabel.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor, constant: -12),

            settingsButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -18),
            settingsButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
    }

    private func updatePermissionFooter() {
        let summary = dataSource.permissionSummary
        permissionLabel.stringValue = summary
        let color: NSColor
        if summary.contains("已开启") {
            color = .systemGreen
        } else if summary.contains("仅通知中心") {
            color = .systemOrange
        } else {
            color = .systemGray
        }
        permissionDot.layer?.backgroundColor = color.cgColor
    }

    // MARK: - Table data

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = items[row] { return 26 }
        return 58
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .header = items[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch items[row] {
        case .header(let title):
            return headerView(title: title)
        case .row(let reminderRow, _, _):
            return rowView(reminderRow, rowIndex: row)
        }
    }

    private func headerView(title: String) -> NSView {
        let view = NSView()
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(separator)
        view.addSubview(label)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            separator.topAnchor.constraint(equalTo: view.topAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 7),
        ])
        return view
    }

    private func rowView(_ row: ReminderRow, rowIndex: Int) -> NSView {
        let view = NSView()
        let reminder = row.reminder
        let expired = isExpired(reminder)

        let timeLabel = NSTextField(labelWithString: ReminderFormatting.timeString(for: reminder))
        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        let dayText: String
        if let next = row.next {
            dayText = ReminderFormatting.dayLabel(for: next)
        } else if reminder.kind == .once, let date = reminder.date {
            dayText = ReminderFormatting.dayLabel(for: date)
        } else {
            dayText = ""
        }
        let dayLabel = NSTextField(labelWithString: dayText)
        dayLabel.font = NSFont.systemFont(ofSize: 11)
        dayLabel.textColor = .secondaryLabelColor
        dayLabel.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: reminder.title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        var recurrence = ReminderFormatting.recurrenceLabel(for: reminder)
        if expired {
            recurrence += " · 已提醒"
        }
        let recurrenceLabel = NSTextField(labelWithString: recurrence)
        recurrenceLabel.font = NSFont.systemFont(ofSize: 11)
        recurrenceLabel.textColor = .secondaryLabelColor
        recurrenceLabel.lineBreakMode = .byTruncatingTail
        recurrenceLabel.translatesAutoresizingMaskIntoConstraints = false

        let toggle = NSSwitch()
        toggle.state = reminder.isEnabled ? .on : .off
        toggle.isEnabled = !expired
        toggle.tag = rowIndex
        toggle.target = self
        toggle.action = #selector(toggleSwitch(_:))
        toggle.translatesAutoresizingMaskIntoConstraints = false

        let menuButton = NSButton(title: "•••", target: self, action: #selector(showRowMenu(_:)))
        menuButton.isBordered = false
        menuButton.font = NSFont.systemFont(ofSize: 12)
        menuButton.tag = rowIndex
        menuButton.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        for subview in [timeLabel, dayLabel, titleLabel, recurrenceLabel, toggle, menuButton, separator] {
            view.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            timeLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            timeLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            timeLabel.widthAnchor.constraint(equalToConstant: 64),
            dayLabel.leadingAnchor.constraint(equalTo: timeLabel.leadingAnchor),
            dayLabel.topAnchor.constraint(equalTo: timeLabel.bottomAnchor, constant: 1),
            dayLabel.widthAnchor.constraint(equalToConstant: 64),

            titleLabel.leadingAnchor.constraint(equalTo: timeLabel.trailingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -10),
            recurrenceLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            recurrenceLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            recurrenceLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -10),

            toggle.trailingAnchor.constraint(equalTo: menuButton.leadingAnchor, constant: -6),
            toggle.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            menuButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            menuButton.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            menuButton.widthAnchor.constraint(equalToConstant: 26),

            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
        ])
        return view
    }

    // MARK: - Actions

    @objc private func createReminder() {
        onNewReminder?()
    }

    @objc private func openNotificationSettings() {
        onOpenNotificationSettings?()
    }

    @objc private func tableDoubleClicked() {
        let index = tableView.clickedRow
        guard index >= 0, index < items.count, case .row(let row, _, _) = items[index] else { return }
        onEdit?(row.reminder)
    }

    @objc private func toggleSwitch(_ sender: NSSwitch) {
        let index = sender.tag
        guard index >= 0, index < items.count, case .row(let row, _, _) = items[index] else { return }
        onToggleEnabled?(row.reminder, sender.state == .on)
    }

    @objc private func showRowMenu(_ sender: NSButton) {
        let index = sender.tag
        guard index >= 0, index < items.count, case .row(let row, _, _) = items[index] else { return }
        let reminder = row.reminder
        let expired = isExpired(reminder)
        let menu = NSMenu()
        menu.autoenablesItems = false

        let editTitle = expired ? "重新安排…" : "编辑…"
        let editItem = NSMenuItem(title: editTitle, action: #selector(editReminder(_:)), keyEquivalent: "")
        editItem.target = self
        editItem.representedObject = reminder.id.uuidString
        menu.addItem(editItem)

        if !expired {
            let toggleTitle = reminder.isEnabled ? "暂停" : "继续"
            let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleReminderFromMenu(_:)), keyEquivalent: "")
            toggleItem.target = self
            toggleItem.representedObject = reminder.id.uuidString
            menu.addItem(toggleItem)
        }

        menu.addItem(.separator())
        let deleteItem = NSMenuItem(title: "删除", action: #selector(deleteReminder(_:)), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.representedObject = reminder.id.uuidString
        menu.addItem(deleteItem)

        let point = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: point, in: sender)
    }

    @objc private func editReminder(_ sender: NSMenuItem) {
        guard let reminder = reminder(from: sender) else { return }
        onEdit?(reminder)
    }

    @objc private func toggleReminderFromMenu(_ sender: NSMenuItem) {
        guard let reminder = reminder(from: sender) else { return }
        onToggleEnabled?(reminder, !reminder.isEnabled)
    }

    @objc private func deleteReminder(_ sender: NSMenuItem) {
        guard let reminder = reminder(from: sender) else { return }
        confirmDelete(reminder)
    }

    private func reminder(from sender: NSMenuItem) -> Reminder? {
        guard let idString = sender.representedObject as? String, let id = UUID(uuidString: idString) else { return nil }
        return items.compactMap { item -> Reminder? in
            if case .row(let row, _, _) = item, row.reminder.id == id { return row.reminder }
            return nil
        }.first
    }

    private func confirmDelete(_ reminder: Reminder) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "删除「\(reminder.title)」？"
        alert.informativeText = "删除后不会再提醒。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.onDelete?(reminder)
        }
    }

    private func isExpired(_ reminder: Reminder) -> Bool {
        guard reminder.kind == .once, let date = reminder.date else { return false }
        return date <= Date()
    }
}
