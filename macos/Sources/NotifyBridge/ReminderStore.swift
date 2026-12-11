import Foundation
import NotifyBridgeCore

/// JSON-backed reminder storage. The file is deliberately outside
/// UserDefaults so it is easy to inspect, back up, and recover.
final class ReminderStore {
    private struct Envelope: Codable {
        var version: Int
        var reminders: [Reminder]
    }

    static let currentVersion = 1

    private let fileURL: URL
    private let lock = NSLock()
    private var storedReminders: [Reminder] = []

    /// Called on the main queue after a successful mutation.
    var onChange: (() -> Void)?

    init(fileURL: URL = ReminderStore.defaultFileURL()) {
        self.fileURL = fileURL
        self.storedReminders = Self.load(from: fileURL)
    }

    var reminders: [Reminder] {
        lock.lock()
        defer { lock.unlock() }
        return storedReminders
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("NotifyBridge", isDirectory: true)
            .appendingPathComponent("reminders.json", isDirectory: false)
    }

    func add(_ reminder: Reminder) {
        mutate { $0.append(reminder) }
    }

    func update(_ reminder: Reminder) {
        mutate { reminders in
            guard let index = reminders.firstIndex(where: { $0.id == reminder.id }) else { return }
            reminders[index] = reminder
        }
    }

    func delete(id: UUID) {
        mutate { $0.removeAll { $0.id == id } }
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        mutate { reminders in
            guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
            reminders[index].isEnabled = enabled
        }
    }

    func setAllEnabled(_ enabled: Bool, ids: Set<UUID>? = nil) {
        mutate { reminders in
            for index in reminders.indices {
                if let ids, !ids.contains(reminders[index].id) { continue }
                reminders[index].isEnabled = enabled
            }
        }
    }

    /// Records the action on the notification. A one-shot is finished after
    /// it fires; a repeating reminder stays enabled and simply records the
    /// last time it was acknowledged.
    func markDone(id: UUID, at date: Date) {
        mutate { reminders in
            guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
            reminders[index].lastFiredAt = date
            if reminders[index].kind == .once {
                reminders[index].isEnabled = false
            }
        }
    }

    private func mutate(_ body: (inout [Reminder]) -> Void) {
        lock.lock()
        var copy = storedReminders
        body(&copy)
        guard copy != storedReminders else {
            lock.unlock()
            return
        }
        storedReminders = copy
        do {
            try Self.save(copy, to: fileURL)
        } catch {
            AppLogger.error("提醒保存失败：\(error.localizedDescription)")
        }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            self?.onChange?()
        }
    }

    private static func load(from fileURL: URL) -> [Reminder] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(Envelope.self, from: data)
            return envelope.reminders
        } catch {
            AppLogger.error("提醒读取失败：\(error.localizedDescription)")
            backupCorruptFile(at: fileURL)
            return []
        }
    }

    private static func save(_ reminders: [Reminder], to fileURL: URL) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let envelope = Envelope(version: currentVersion, reminders: reminders)
        let data = try encoder.encode(envelope)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func backupCorruptFile(at fileURL: URL) {
        let backup = fileURL.deletingLastPathComponent()
            .appendingPathComponent("reminders.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.copyItem(at: fileURL, to: backup)
            AppLogger.error("已备份损坏的提醒数据：\(backup.path)")
        } catch {
            AppLogger.error("无法备份损坏的提醒数据：\(error.localizedDescription)")
        }
    }
}
