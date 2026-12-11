import AppKit
import NotifyBridgeCore

/// Sheet that creates or edits a reminder. The window is programmatic, like
/// NotificationRulesWindowController, so it matches the rest of the app.
final class ReminderEditorWindowController: NSWindowController {
    var onSave: ((Reminder, Bool) -> Void)?

    private var reminder: Reminder
    private let isNew: Bool
    private var repeatIndex: Int

    private let titleField = NSTextField()
    private let datePicker = NSDatePicker()
    private let timePicker = NSDatePicker()
    private let repeatPopup = NSPopUpButton()
    private let weekdayControl = NSSegmentedControl()
    private let monthPopup = NSPopUpButton()
    private let dayPopup = NSPopUpButton()
    private let noteField = NSTextField()
    private let soundCheckbox = NSButton(checkboxWithTitle: "到点弹横幅并响铃", target: nil, action: nil)
    private let monthlyLabel = NSTextField(labelWithString: "每月")
    private let errorLabel = NSTextField(labelWithString: "")

    private var weeklyRow: NSStackView?
    private var weeklyHintRow: NSStackView?
    private var monthlyRow: NSStackView?
    private var deferredConstraints: [NSLayoutConstraint] = []
    private let contentStack = NSStackView()
    private let buttonRow = NSStackView()

    private enum RepeatOption: Int, CaseIterable {
        case once, daily, weekdays, weekly, monthly, yearly

        var title: String {
            switch self {
            case .once: return "不重复"
            case .daily: return "每天"
            case .weekdays: return "工作日"
            case .weekly: return "每周"
            case .monthly: return "每月"
            case .yearly: return "每年"
            }
        }

        var kind: Reminder.Kind {
            switch self {
            case .once: return .once
            case .daily: return .daily
            case .weekdays: return .weekdays
            case .weekly: return .weekly
            case .monthly: return .monthly
            case .yearly: return .yearly
            }
        }
    }

    init(reminder: Reminder, isNew: Bool) {
        self.reminder = reminder
        self.isNew = isNew
        self.repeatIndex = Self.repeatIndex(for: reminder.kind)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 440),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = isNew ? "新建提醒" : "编辑提醒"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildContent()
        populate()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(over parent: NSWindow?) {
        guard let window, let parent, window.sheetParent == nil else { return }
        parent.beginSheet(window, completionHandler: nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self.titleField)
            // Installing the field editor can leave it blank when the sheet
            // animates in, so re-apply the value once the editor is live.
            self.titleField.stringValue = self.reminder.title
            self.noteField.stringValue = self.reminder.note
        }
    }

    private func dismiss() {
        guard let window, let parent = window.sheetParent else { return }
        parent.endSheet(window)
    }

    private static func repeatIndex(for kind: Reminder.Kind) -> Int {
        switch kind {
        case .once: return RepeatOption.once.rawValue
        case .daily: return RepeatOption.daily.rawValue
        case .weekdays: return RepeatOption.weekdays.rawValue
        case .weekly: return RepeatOption.weekly.rawValue
        case .monthly: return RepeatOption.monthly.rawValue
        case .yearly: return RepeatOption.yearly.rawValue
        }
    }

    // MARK: - Build

    private func buildContent() {
        guard let contentView = window?.contentView else { return }

        titleField.placeholderString = "要提醒什么？"
        titleField.font = NSFont.systemFont(ofSize: 13)
        titleField.translatesAutoresizingMaskIntoConstraints = false

        datePicker.datePickerStyle = .textFieldAndStepper
        datePicker.datePickerElements = .yearMonthDay
        datePicker.datePickerMode = .single
        datePicker.translatesAutoresizingMaskIntoConstraints = false
        datePicker.widthAnchor.constraint(equalToConstant: 112).isActive = true

        timePicker.datePickerStyle = .textFieldAndStepper
        timePicker.datePickerElements = .hourMinute
        timePicker.datePickerMode = .single
        timePicker.translatesAutoresizingMaskIntoConstraints = false
        timePicker.widthAnchor.constraint(equalToConstant: 88).isActive = true

        repeatPopup.addItems(withTitles: RepeatOption.allCases.map(\.title))
        repeatPopup.target = self
        repeatPopup.action = #selector(repeatChanged)
        repeatPopup.translatesAutoresizingMaskIntoConstraints = false

        weekdayControl.segmentStyle = .rounded
        weekdayControl.trackingMode = .selectAny
        weekdayControl.segmentCount = 7
        for (index, title) in ["一", "二", "三", "四", "五", "六", "日"].enumerated() {
            weekdayControl.setLabel(title, forSegment: index)
            weekdayControl.setWidth(30, forSegment: index)
        }
        weekdayControl.target = self
        weekdayControl.action = #selector(weekdayChanged)
        weekdayControl.translatesAutoresizingMaskIntoConstraints = false

        monthPopup.addItems(withTitles: (1...12).map { "\($0)月" })
        monthPopup.target = self
        monthPopup.action = #selector(monthlyChanged)
        monthPopup.translatesAutoresizingMaskIntoConstraints = false
        monthPopup.widthAnchor.constraint(equalToConstant: 76).isActive = true

        dayPopup.target = self
        dayPopup.action = #selector(monthlyChanged)
        dayPopup.translatesAutoresizingMaskIntoConstraints = false
        dayPopup.widthAnchor.constraint(equalToConstant: 76).isActive = true

        noteField.placeholderString = "备注（可选）"
        noteField.font = NSFont.systemFont(ofSize: 13)
        noteField.translatesAutoresizingMaskIntoConstraints = false

        soundCheckbox.font = NSFont.systemFont(ofSize: 12)
        soundCheckbox.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.font = NSFont.systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.maximumNumberOfLines = 0
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let titleRow = row("提醒内容", [titleField])
        let timeRow = row("时间", [datePicker, timePicker])
        let repeatRow = row("重复", [repeatPopup])
        weeklyRow = row("每周", [weekdayControl])
        weeklyHintRow = hintRow("选中的星期才会提醒；取消全部选中后保存会提示至少选择一天。", width: contentStack)
        monthlyRow = monthlyRowView()
        let noteRow = row("备注", [noteField])
        let soundRow = row("提醒方式", [soundCheckbox])
        let soundHintRow = hintRow("取消勾选后只放进通知中心，不弹横幅、不响铃；专注模式也可能把横幅延后。", width: contentStack)
        let errorRow = errorRow()

        let rows: [NSView] = [titleRow, timeRow, repeatRow, weeklyRow!, weeklyHintRow!, monthlyRow!, noteRow, soundRow, soundHintRow, errorRow]
        for view in rows {
            contentStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate(deferredConstraints)
        deferredConstraints.removeAll()

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.bezelStyle = .rounded
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        let saveButton = NSButton(title: "保存", target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        saveButton.bezelStyle = .rounded
        saveButton.translatesAutoresizingMaskIntoConstraints = false

        buttonRow.addArrangedSubview(cancelButton)
        buttonRow.addArrangedSubview(saveButton)
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 10
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(contentStack)
        contentView.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            contentStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 22),
            contentStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -22),

            buttonRow.topAnchor.constraint(greaterThanOrEqualTo: contentStack.bottomAnchor, constant: 12),
            buttonRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -22),
            buttonRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])
    }

    private func row(_ labelText: String, _ controls: [NSView]) -> NSStackView {
        let label = NSTextField(labelWithString: labelText)
        label.font = NSFont.systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(label)
        for control in controls { row.addArrangedSubview(control) }
        return row
    }

    private func hintRow(_ text: String, width: NSView) -> NSStackView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        // 64 + 10 (spacing) lines the hint up with the controls after the
        // 64pt label; the row itself is exactly as wide as the form.
        spacer.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let hint = NSTextField(labelWithString: text)
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.maximumNumberOfLines = 0
        hint.lineBreakMode = .byWordWrapping
        hint.translatesAutoresizingMaskIntoConstraints = false
        // The hint and the form share no ancestor until the row is added to
        // the stack, so activating this now would throw. Defer it.
        deferredConstraints.append(hint.widthAnchor.constraint(equalTo: width.widthAnchor, constant: -74))

        let row = NSStackView(views: [spacer, hint])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func errorRow() -> NSStackView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let row = NSStackView(views: [spacer, errorLabel])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        deferredConstraints.append(errorLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -74))
        return row
    }

    private func monthlyRowView() -> NSStackView {
        monthlyLabel.font = NSFont.systemFont(ofSize: 12)
        monthlyLabel.textColor = .secondaryLabelColor
        monthlyLabel.alignment = .right
        monthlyLabel.setContentHuggingPriority(.required, for: .horizontal)
        monthlyLabel.translatesAutoresizingMaskIntoConstraints = false
        monthlyLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(monthlyLabel)
        row.addArrangedSubview(monthPopup)
        row.addArrangedSubview(dayPopup)
        return row
    }

    // MARK: - Populate

    private func populate() {
        let calendar = Calendar.current
        let baseDate = reminder.date ?? Date().addingTimeInterval(3600)
        datePicker.dateValue = baseDate
        let hour = reminder.hour ?? calendar.component(.hour, from: baseDate)
        let minute = reminder.minute ?? calendar.component(.minute, from: baseDate)
        timePicker.dateValue = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: baseDate) ?? baseDate

        titleField.stringValue = reminder.title
        noteField.stringValue = reminder.note
        soundCheckbox.state = reminder.soundEnabled ? .on : .off
        repeatPopup.selectItem(at: repeatIndex)

        let days = reminder.effectiveWeekdays.isEmpty ? [2, 3, 4, 5, 6] : reminder.effectiveWeekdays
        for (index, weekday) in [2, 3, 4, 5, 6, 7, 1].enumerated() {
            weekdayControl.setSelected(days.contains(weekday), forSegment: index)
        }

        populateDays(count: 31, selected: reminder.dayOfMonth ?? 1)
        if let month = reminder.month {
            monthPopup.selectItem(at: month - 1)
            populateDays(count: daysInMonth(month), selected: reminder.dayOfMonth ?? 1)
        }
        updateVisibility()
    }

    private func daysInMonth(_ month: Int) -> Int {
        let calendar = Calendar.current
        var components = DateComponents()
        components.year = 2024
        components.month = month
        components.day = 1
        guard let date = calendar.date(from: components) else { return 31 }
        return calendar.range(of: .day, in: .month, for: date)?.count ?? 31
    }

    private func populateDays(count: Int, selected: Int) {
        dayPopup.removeAllItems()
        dayPopup.addItems(withTitles: (1...max(count, 1)).map { "\($0)日" })
        let index = min(max(selected, 1), count) - 1
        dayPopup.selectItem(at: index)
    }

    private func updateVisibility() {
        let option = RepeatOption(rawValue: repeatIndex) ?? .once
        datePicker.isHidden = option != .once
        weeklyRow?.isHidden = option != .weekly
        weeklyHintRow?.isHidden = option != .weekly
        monthlyRow?.isHidden = !(option == .monthly || option == .yearly)
        monthPopup.isHidden = option != .yearly
        monthlyLabel.stringValue = option == .yearly ? "每年" : "每月"
        if option == .monthly {
            if dayPopup.numberOfItems != 31 {
                populateDays(count: 31, selected: dayPopup.indexOfSelectedItem + 1)
            }
        } else if option == .yearly {
            let month = max(monthPopup.indexOfSelectedItem + 1, 1)
            populateDays(count: daysInMonth(month), selected: dayPopup.indexOfSelectedItem + 1)
        }
        updateSheetHeight()
    }

    /// The repeat choice changes how many rows are visible, so the sheet takes
    /// the height its content needs instead of leaving a large blank area.
    private func updateSheetHeight() {
        guard let window, let contentView = window.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let buttons = max(buttonRow.fittingSize.height, 24)
        let height = ceil(contentStack.fittingSize.height + 18 + 12 + buttons + 14)
        guard abs(height - contentView.frame.height) > 0.5 else { return }
        window.setContentSize(NSSize(width: contentView.frame.width, height: height))
    }

    // MARK: - Actions

    @objc private func repeatChanged() {
        repeatIndex = max(repeatPopup.indexOfSelectedItem, 0)
        updateVisibility()
    }

    @objc private func weekdayChanged() {}

    @objc private func monthlyChanged() {
        guard (RepeatOption(rawValue: repeatIndex) ?? .once) == .yearly else { return }
        let month = max(monthPopup.indexOfSelectedItem + 1, 1)
        let selected = dayPopup.indexOfSelectedItem + 1
        populateDays(count: daysInMonth(month), selected: selected)
    }

    @objc private func cancel() {
        dismiss()
    }

    @objc private func save() {
        guard let updated = makeReminder() else { return }
        onSave?(updated, isNew)
        dismiss()
    }

    private func makeReminder() -> Reminder? {
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            showError("请填写提醒内容。")
            return nil
        }
        guard title.count <= 80 else {
            showError("提醒内容不要超过 80 个字。")
            return nil
        }

        let calendar = Calendar.current
        let option = RepeatOption(rawValue: repeatIndex) ?? .once
        var result = reminder
        result.title = title
        result.note = noteField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        result.soundEnabled = soundCheckbox.state == .on
        result.kind = option.kind

        switch option {
        case .once:
            var dateComponents = calendar.dateComponents([.year, .month, .day], from: datePicker.dateValue)
            let clock = calendar.dateComponents([.hour, .minute], from: timePicker.dateValue)
            dateComponents.hour = clock.hour
            dateComponents.minute = clock.minute
            dateComponents.second = 0
            guard let date = calendar.date(from: dateComponents) else {
                showError("无法识别这个时间，请重新选择。")
                return nil
            }
            guard date > Date() else {
                showError("这个时间已经过去了，请选择更晚的时间。")
                return nil
            }
            result.date = date
            result.hour = nil
            result.minute = nil
            result.weekdays = []
            result.dayOfMonth = nil
            result.month = nil
        case .daily, .weekdays, .weekly:
            let clock = calendar.dateComponents([.hour, .minute], from: timePicker.dateValue)
            result.hour = clock.hour
            result.minute = clock.minute
            result.date = nil
            result.dayOfMonth = nil
            result.month = nil
            if option == .weekly {
                let selected = selectedWeekdays()
                guard !selected.isEmpty else {
                    showError("请至少选择一天。")
                    return nil
                }
                result.weekdays = selected
            } else {
                result.weekdays = []
            }
        case .monthly:
            let clock = calendar.dateComponents([.hour, .minute], from: timePicker.dateValue)
            result.hour = clock.hour
            result.minute = clock.minute
            result.date = nil
            result.weekdays = []
            result.month = nil
            result.dayOfMonth = max(dayPopup.indexOfSelectedItem + 1, 1)
        case .yearly:
            let clock = calendar.dateComponents([.hour, .minute], from: timePicker.dateValue)
            result.hour = clock.hour
            result.minute = clock.minute
            result.date = nil
            result.weekdays = []
            result.month = max(monthPopup.indexOfSelectedItem + 1, 1)
            result.dayOfMonth = max(dayPopup.indexOfSelectedItem + 1, 1)
        }
        return result
    }

    private func selectedWeekdays() -> [Int] {
        [2, 3, 4, 5, 6, 7, 1].enumerated().compactMap { index, weekday in
            weekdayControl.isSelected(forSegment: index) ? weekday : nil
        }.sorted()
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        updateSheetHeight()
        NSSound.beep()
    }
}
