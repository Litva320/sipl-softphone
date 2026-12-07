import CSQLite
import Foundation
import os

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

@MainActor
final class DatabaseService {
    private nonisolated(unsafe) var database: OpaquePointer?
    private let databaseURL: URL
    private let busyTimeout: Int32
    var onWriteStateChanged: ((String?) -> Void)?
    private(set) var writeError: String? {
        didSet { onWriteStateChanged?(writeError) }
    }
    private enum Value {
        case text(String), number(Double), null
    }
    private struct Write {
        let key: String
        let sql: String
        let values: [Value]
    }
    private var pendingWrites: [Write] = []
    private var schemaReady = false
    private var isMigrating = false
    private var pendingContacts: [String: Contact] = [:]
    var hasPendingWrites: Bool { !pendingWrites.isEmpty }

    /// Хранить историю бессрочно нельзя: база читается в интерфейсе, и через
    /// годы работы в контакт-центре она «распухла» бы до секундных задержек.
    static let maxCallRecords = 10_000
    static let maxSystemMessages = 2_000

    private static let logger = Logger(subsystem: "ru.sipl.mac", category: "database")

    init(url: URL? = nil, busyTimeout: Int32 = 2_000) {
        databaseURL = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SIPL/sipl.sqlite3")
        self.busyTimeout = busyTimeout
        openDatabase()
        migrate()
        pruneHistory()
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    func fetchContacts() -> [Contact] {
        let sql = "SELECT id, phone, normalized_phone, name, note, created_at, updated_at FROM contacts ORDER BY updated_at DESC"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [Contact] = []
        readRows(statement) { statement in
            guard let id = UUID(uuidString: text(statement, 0)) else { return }
            result.append(Contact(
                id: id,
                phone: text(statement, 1),
                normalizedPhone: text(statement, 2),
                name: text(statement, 3),
                note: text(statement, 4),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5)),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
            ))
        }
        return result
    }

    func fetchCalls() -> [CallRecord] {
        let sql = "SELECT id, contact_id, phone, display_name, direction, result, started_at, answered_at, ended_at, duration FROM calls ORDER BY started_at DESC"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [CallRecord] = []
        readRows(statement) { statement in
            guard let id = UUID(uuidString: text(statement, 0)),
                  let direction = CallDirection(rawValue: text(statement, 4)),
                  let callResult = CallResult(rawValue: text(statement, 5)) else { return }
            let contactText = text(statement, 1)
            let answeredValue = sqlite3_column_type(statement, 7) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, 7))
            result.append(CallRecord(
                id: id,
                contactID: UUID(uuidString: contactText),
                phone: text(statement, 2),
                displayName: text(statement, 3),
                direction: direction,
                result: callResult,
                startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
                answeredAt: answeredValue,
                endedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 8)),
                duration: sqlite3_column_double(statement, 9)
            ))
        }
        return result
    }

    func fetchReminders() -> [CallbackReminder] {
        let sql = "SELECT id, contact_id, phone, fire_at, created_at FROM callback_reminders WHERE completed = 0 ORDER BY fire_at ASC"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [CallbackReminder] = []
        readRows(statement) { statement in
            guard let id = UUID(uuidString: text(statement, 0)),
                  let contactID = UUID(uuidString: text(statement, 1)) else { return }
            result.append(CallbackReminder(
                id: id,
                contactID: contactID,
                phone: text(statement, 2),
                fireAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
            ))
        }
        return result
    }

    func fetchSystemMessages() -> [SystemMessage] {
        let sql = "SELECT id, sender, body, received_at, is_read FROM system_messages ORDER BY received_at DESC"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var result: [SystemMessage] = []
        readRows(statement) { statement in
            guard let id = UUID(uuidString: text(statement, 0)) else { return }
            result.append(SystemMessage(
                id: id,
                sender: text(statement, 1),
                body: text(statement, 2),
                receivedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                isRead: sqlite3_column_int(statement, 4) != 0
            ))
        }
        return result
    }

    func save(_ message: SystemMessage) {
        write(key: "message-" + message.id.uuidString,
              sql: "INSERT OR REPLACE INTO system_messages (id, sender, body, received_at, is_read) VALUES (?, ?, ?, ?, ?)",
              values: [.text(message.id.uuidString), .text(message.sender), .text(message.body),
                       .number(message.receivedAt.timeIntervalSince1970), .number(message.isRead ? 1 : 0)])
        if !hasPendingWrites { pruneHistory() }
    }

    func markSystemMessagesRead(through date: Date) {
        write(key: "system-messages-read",
              sql: "UPDATE system_messages SET is_read = 1 WHERE is_read = 0 AND received_at <= ?",
              values: [.number(date.timeIntervalSince1970)])
    }

    func save(_ reminder: CallbackReminder) {
        write(key: "reminder-" + reminder.id.uuidString,
              sql: "INSERT OR REPLACE INTO callback_reminders (id, contact_id, phone, fire_at, created_at, completed) VALUES (?, ?, ?, ?, ?, 0)",
              values: [.text(reminder.id.uuidString), .text(reminder.contactID.uuidString), .text(reminder.phone),
                       .number(reminder.fireAt.timeIntervalSince1970), .number(reminder.createdAt.timeIntervalSince1970)])
    }

    func completeReminder(id: UUID) {
        write(key: "complete-" + id.uuidString, sql: "UPDATE callback_reminders SET completed = 1 WHERE id = ?", values: [.text(id.uuidString)])
    }

    /// Ищет контакт по индексу normalized_phone одним SQL-запросом вместо
    /// чтения всей таблицы в память.
    func findContact(normalizedPhone: String) -> Contact? {
        if let pending = pendingContacts[normalizedPhone] { return pending }
        let sql = "SELECT id, phone, normalized_phone, name, note, created_at, updated_at FROM contacts WHERE normalized_phone = ? LIMIT 1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            logFailure("prepare", sql)
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard let statement else { return nil }
        bind(normalizedPhone, to: 1, in: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        guard let id = UUID(uuidString: text(statement, 0)) else { return nil }
        return Contact(
            id: id,
            phone: text(statement, 1),
            normalizedPhone: text(statement, 2),
            name: text(statement, 3),
            note: text(statement, 4),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
        )
    }

    func contact(for phone: String, suggestedName: String = "") -> Contact {
        let normalized = normalizePhone(phone)
        if let existing = findContact(normalizedPhone: normalized) { return existing }
        let now = Date()
        let contact = Contact(id: UUID(), phone: phone, normalizedPhone: normalized, name: suggestedName, note: "", createdAt: now, updatedAt: now)
        save(contact)
        return contact
    }

    func save(_ contact: Contact) {
        pendingContacts[contact.normalizedPhone] = contact
        write(key: "contact-" + contact.id.uuidString,
              sql: "INSERT OR REPLACE INTO contacts (id, phone, normalized_phone, name, note, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
              values: [.text(contact.id.uuidString), .text(contact.phone), .text(contact.normalizedPhone),
                       .text(contact.name), .text(contact.note), .number(contact.createdAt.timeIntervalSince1970),
                       .number(contact.updatedAt.timeIntervalSince1970)])
        if !hasPendingWrites { pendingContacts.removeValue(forKey: contact.normalizedPhone) }
    }

    func save(_ call: CallRecord) {
        write(key: "call-" + call.id.uuidString,
              sql: "INSERT OR REPLACE INTO calls (id, contact_id, phone, display_name, direction, result, started_at, answered_at, ended_at, duration) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
              values: [.text(call.id.uuidString), call.contactID.map { .text($0.uuidString) } ?? .null,
                       .text(call.phone), .text(call.displayName), .text(call.direction.rawValue), .text(call.result.rawValue),
                       .number(call.startedAt.timeIntervalSince1970), call.answeredAt.map { .number($0.timeIntervalSince1970) } ?? .null,
                       .number(call.endedAt.timeIntervalSince1970), .number(call.duration)])
        if !hasPendingWrites { pruneHistory() }
    }

    private func write(key: String, sql: String, values: [Value]) {
        let operation = Write(key: key, sql: sql, values: values)
        if pendingWrites.isEmpty, perform(operation) { return }
        // Repeated note edits retain the newest draft, not every keystroke.
        if let index = pendingWrites.firstIndex(where: { $0.key == key }) {
            pendingWrites[index] = operation
        } else {
            pendingWrites.append(operation)
        }
        writeError = "Есть несохранённые данные. Не закрывайте SIPL; нажмите «Повторить сохранение»."
    }

    func retryPendingWrites() {
        if database == nil { openDatabase() }
        if !schemaReady { migrate() }
        guard database != nil, schemaReady else { return }
        while let operation = pendingWrites.first {
            guard perform(operation) else { return }
            pendingWrites.removeFirst()
        }
        guard database != nil else { return }
        pendingContacts.removeAll()
        writeError = nil
        pruneHistory()
    }

    private func perform(_ operation: Write) -> Bool {
        guard schemaReady else { return false }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, operation.sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            writeError = "Не удалось сохранить данные в базе. Повторите сохранение."
            return false
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in operation.values.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch value {
            case let .text(text):
                status = text.withCString { sqlite3_bind_text(statement, index, $0, -1, sqliteTransient) }
            case let .number(number): status = sqlite3_bind_double(statement, index, number)
            case .null: status = sqlite3_bind_null(statement, index)
            }
            guard status == SQLITE_OK else {
                writeError = "Не удалось подготовить данные к сохранению."
                return false
            }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            writeError = "Не удалось сохранить данные. Не закрывайте SIPL; повторите сохранение."
            return false
        }
        return true
    }

    private func openDatabase() {
        let manager = FileManager.default
        try? manager.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let url = databaseURL
        let status = sqlite3_open_v2(
            url.path,
            &database,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )
        guard status == SQLITE_OK, database != nil else {
            Self.logger.error("Не удалось открыть базу \(url.path): \(Self.lastError(self.database), privacy: .public)")
            if let database { sqlite3_close(database) }
            database = nil
            writeError = "База недоступна. Изменения не будут сохранены до восстановления доступа."
            return
        }
        sqlite3_busy_timeout(database, busyTimeout)
    }

    private func migrate() {
        schemaReady = true
        isMigrating = true
        defer { isMigrating = false }
        execute("PRAGMA journal_mode=WAL")
        execute("""
            CREATE TABLE IF NOT EXISTS contacts (
                id TEXT PRIMARY KEY,
                phone TEXT NOT NULL,
                normalized_phone TEXT NOT NULL UNIQUE,
                name TEXT NOT NULL DEFAULT '',
                note TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            )
        """)
        execute("""
            CREATE TABLE IF NOT EXISTS calls (
                id TEXT PRIMARY KEY,
                contact_id TEXT,
                phone TEXT NOT NULL,
                display_name TEXT NOT NULL DEFAULT '',
                direction TEXT NOT NULL,
                result TEXT NOT NULL,
                started_at REAL NOT NULL,
                answered_at REAL,
                ended_at REAL NOT NULL,
                duration REAL NOT NULL DEFAULT 0
            )
        """)
        execute("CREATE INDEX IF NOT EXISTS idx_calls_started_at ON calls(started_at DESC)")
        execute("CREATE INDEX IF NOT EXISTS idx_contacts_phone ON contacts(normalized_phone)")
        execute("""
            CREATE TABLE IF NOT EXISTS callback_reminders (
                id TEXT PRIMARY KEY,
                contact_id TEXT NOT NULL,
                phone TEXT NOT NULL,
                fire_at REAL NOT NULL,
                created_at REAL NOT NULL,
                completed INTEGER NOT NULL DEFAULT 0
            )
        """)
        execute("CREATE INDEX IF NOT EXISTS idx_reminders_fire_at ON callback_reminders(fire_at)")
        execute("""
            CREATE TABLE IF NOT EXISTS system_messages (
                id TEXT PRIMARY KEY,
                sender TEXT NOT NULL,
                body TEXT NOT NULL,
                received_at REAL NOT NULL,
                is_read INTEGER NOT NULL DEFAULT 0
            )
        """)
        execute("CREATE INDEX IF NOT EXISTS idx_system_messages_received_at ON system_messages(received_at DESC)")
        if schemaReady { renormalizeContactPhones() }
    }

    /// Схема 1: ключи контактов пересчитаны по normalizePhone. Прежняя
    /// нормализация превращала 00380… в +3800380…, поэтому один абонент мог
    /// храниться дважды; такие записи сливаются в самую свежую.
    private func renormalizeContactPhones() {
        guard userVersion() < 1 else { return }
        struct Row { let id, key, newKey, name, note: String }
        var rows: [Row] = []
        var statement: OpaquePointer?
        let sql = "SELECT id, phone, normalized_phone, name, note FROM contacts ORDER BY updated_at DESC"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            logFailure("Чтение контактов для миграции", sql)
            return
        }
        readRows(statement) { row in
            rows.append(Row(id: text(row, 0), key: text(row, 2), newKey: normalizePhone(text(row, 1)),
                            name: text(row, 3), note: text(row, 4)))
        }
        sqlite3_finalize(statement)

        var groups: [String: [Row]] = [:]
        for row in rows { groups[row.newKey, default: []].append(row) }
        let changed = groups.filter { key, group in group.count > 1 || group[0].key != key }

        func run(_ sql: String, _ values: [Value]) -> Bool {
            perform(Write(key: "migration", sql: sql, values: values))
        }
        // Без транзакции частичное слияние нельзя откатить: пробуем при следующем запуске.
        guard execute("BEGIN IMMEDIATE") else {
            Self.logger.error("Миграция номеров контактов отложена: база занята")
            return
        }
        var ok = true
        // Сначала временные ключи, чтобы UNIQUE не мешал обмену ключами между группами.
        for (_, group) in changed where ok {
            let survivor = group[0]
            var name = survivor.name
            var notes = survivor.note.isEmpty ? [] : [survivor.note]
            for duplicate in group.dropFirst() where ok {
                if name.isEmpty { name = duplicate.name }
                if !duplicate.note.isEmpty, !notes.contains(duplicate.note) { notes.append(duplicate.note) }
                ok = run("UPDATE calls SET contact_id = ? WHERE contact_id = ?", [.text(survivor.id), .text(duplicate.id)])
                    && run("UPDATE callback_reminders SET contact_id = ? WHERE contact_id = ?", [.text(survivor.id), .text(duplicate.id)])
                    && run("DELETE FROM contacts WHERE id = ?", [.text(duplicate.id)])
            }
            ok = ok && run("UPDATE contacts SET normalized_phone = ?, name = ?, note = ? WHERE id = ?",
                           [.text("migrating:" + survivor.id), .text(name), .text(notes.joined(separator: "\n\n")), .text(survivor.id)])
        }
        for (key, group) in changed where ok {
            ok = run("UPDATE contacts SET normalized_phone = ? WHERE id = ?", [.text(key), .text(group[0].id)])
        }
        if ok {
            execute("PRAGMA user_version = 1")
            execute("COMMIT")
        } else {
            execute("ROLLBACK")
            Self.logger.error("Миграция номеров контактов отменена")
        }
    }

    private func userVersion() -> Int32 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int(statement, 0) : 0
    }

    @discardableResult
    private func execute(_ sql: String) -> Bool {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        if status != SQLITE_OK {
            if isMigrating {
                schemaReady = false
                writeError = "Не удалось открыть таблицы базы. Данные не сохранены; повторите попытку."
            }
            let reason = errorMessage.map { String(cString: $0) } ?? "unknown"
            Self.logger.error("SQL ошибка (\(reason, privacy: .public)): \(sql, privacy: .public)")
            if let errorMessage { sqlite3_free(errorMessage) }
            return false
        }
        return true
    }

    /// Удаляет самые старые записи, оставляя последние maxCallRecords звонков
    /// и maxSystemMessages сообщений.
    private func pruneHistory() {
        execute("""
            DELETE FROM calls WHERE id NOT IN (
                SELECT id FROM calls ORDER BY started_at DESC LIMIT \(Self.maxCallRecords)
            )
        """)
        execute("""
            DELETE FROM system_messages WHERE id NOT IN (
                SELECT id FROM system_messages ORDER BY received_at DESC LIMIT \(Self.maxSystemMessages)
            )
        """)
    }

    private func logFailure(_ stage: String, _ sql: String) {
        Self.logger.error("\(stage, privacy: .public) не удался: \(Self.lastError(self.database), privacy: .public) — \(sql, privacy: .public)")
    }

    private static func lastError(_ database: OpaquePointer?) -> String {
        guard let database, let message = sqlite3_errmsg(database) else { return "unknown" }
        return String(cString: message)
    }

    private func bind(_ value: String, to index: Int32, in statement: OpaquePointer) {
        _ = value.withCString { pointer in
            sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient)
        }
    }

    /// Перебирает строки выборки, отличая конец данных от ошибки чтения.
    private func readRows(_ statement: OpaquePointer?, into row: (OpaquePointer) -> Void) {
        guard let statement else { return }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_ROW {
                row(statement)
                continue
            }
            if status != SQLITE_DONE {
                Self.logger.error("Чтение не удалось: \(Self.lastError(self.database), privacy: .public)")
            }
            break
        }
    }

    private func text(_ statement: OpaquePointer?, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: value)
    }
}
