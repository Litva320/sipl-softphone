import Foundation

enum CallDirection: String, Codable, CaseIterable {
    case incoming
    case outgoing

    var title: String { self == .incoming ? "Входящий" : "Исходящий" }
    var symbol: String { self == .incoming ? "arrow.down.left" : "arrow.up.right" }
}

enum CallResult: String, Codable, CaseIterable {
    case completed
    case missed
    case rejected
    case noAnswer
    case cancelled
    case failed

    var title: String {
        switch self {
        case .completed: "Завершён"
        case .missed: "Пропущен"
        case .rejected: "Отклонён"
        case .noAnswer: "Нет ответа"
        case .cancelled: "Отменён"
        case .failed: "Ошибка"
        }
    }
}

struct Contact: Identifiable, Hashable, Codable {
    var id: UUID
    var phone: String
    var normalizedPhone: String
    var name: String
    var note: String
    var createdAt: Date
    var updatedAt: Date

    var displayName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Неизвестный абонент" : name
    }

    var initials: String {
        let words = displayName.split(separator: " ").prefix(2)
        let result = words.compactMap(\.first).map(String.init).joined()
        return result.isEmpty ? "?" : result.uppercased()
    }
}

enum QuickDialSort: String, CaseIterable, Codable, Identifiable {
    case pinnedFirst
    case name
    case phone
    case recentlyUsed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pinnedFirst: "Закреплённые сначала"
        case .name: "По имени"
        case .phone: "По номеру"
        case .recentlyUsed: "Недавно использованные"
        }
    }

    var shortTitle: String {
        switch self {
        case .pinnedFirst: "ЗАКРЕПЛЁННЫЕ"
        case .name: "ИМЯ"
        case .phone: "НОМЕР"
        case .recentlyUsed: "ПОСЛЕДНИЕ"
        }
    }
}

struct QuickDialEntry: Identifiable, Hashable, Codable {
    var id: UUID
    var phone: String
    var name: String
    var isPinned: Bool
    var createdAt: Date
    var lastUsedAt: Date?

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Без названия" : trimmed
    }

    var normalizedPhone: String { normalizePhone(phone) }
}

struct CallRecord: Identifiable, Hashable, Codable {
    var id: UUID
    var contactID: UUID?
    var phone: String
    var displayName: String
    var direction: CallDirection
    var result: CallResult
    var startedAt: Date
    var answeredAt: Date?
    var endedAt: Date
    var duration: TimeInterval

    var durationText: String {
        guard duration > 0 else { return result.title }
        let seconds = Int(duration.rounded())
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

struct CallbackReminder: Identifiable, Hashable, Codable {
    var id: UUID
    var contactID: UUID
    var phone: String
    var fireAt: Date
    var createdAt: Date
}

struct SystemMessage: Identifiable, Hashable, Codable {
    var id: UUID
    var sender: String
    var body: String
    var receivedAt: Date
    var isRead: Bool
}

struct CallDiagnostics: Equatable {
    var codec: String = "G.711"
    var latencyMs: Int = 0
    var jitterMs: Int = 0
    var packetLossPercent: Double = 0

    var summary: String {
        "\(codec) · \(latencyMs) мс · джиттер \(jitterMs) мс · потери \(String(format: "%.1f", packetLossPercent))%"
    }
}

enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "Все"
    case missed = "Пропущенные"
    case incoming = "Входящие"
    case outgoing = "Исходящие"

    var id: String { rawValue }
}

enum AppSection {
    case calls
    case history
    case settings
}

enum SIPLineStatus: Equatable {
    case online
    case connecting
    case reconnecting
    case notConfigured
    case error
    case offline

    var title: String {
        switch self {
        case .online: "НА ЛИНИИ"
        case .connecting: "ПОДКЛЮЧАЕМСЯ"
        case .reconnecting: "ВОССТАНАВЛИВАЕМ СВЯЗЬ"
        case .notConfigured: "SIP НЕ НАСТРОЕН"
        case .error: "ОШИБКА SIP"
        case .offline: "ОФЛАЙН"
        }
    }

    var lineTitle: String {
        switch self {
        case .online: "ЛИНИЯ ГОТОВА"
        case .connecting: "ПОДКЛЮЧЕНИЕ…"
        case .reconnecting: "ПЕРЕПОДКЛЮЧЕНИЕ…"
        case .notConfigured: "ЗАПОЛНИТЕ НАСТРОЙКИ"
        case .error: "НЕТ РЕГИСТРАЦИИ"
        case .offline: "ЛИНИЯ ОТКЛЮЧЕНА"
        }
    }

    var acceptsCalls: Bool { self == .online }

    var diagnosticName: String {
        switch self {
        case .online: "online"
        case .connecting: "connecting"
        case .reconnecting: "reconnecting"
        case .notConfigured: "not_configured"
        case .error: "error"
        case .offline: "offline"
        }
    }
}

enum CallPhase: Equatable {
    case idle
    case incoming(Contact)
    case dialing(Contact, startedAt: Date)
    case connected(Contact, connectedAt: Date)

    var contact: Contact? {
        switch self {
        case .idle: nil
        case let .incoming(contact), let .dialing(contact, _), let .connected(contact, _): contact
        }
    }

    var diagnosticName: String {
        switch self {
        case .idle: "idle"
        case .incoming: "incoming"
        case .dialing: "dialing"
        case .connected: "connected"
        }
    }
}

enum ConnectionQuality: Int, CaseIterable {
    case unavailable = 0
    case poor = 1
    case fair = 2
    case good = 3
    case excellent = 4

    var title: String {
        switch self {
        case .unavailable: "Нет данных"
        case .poor: "Слабая"
        case .fair: "Средняя"
        case .good: "Хорошая"
        case .excellent: "Отличная"
        }
    }
}

extension Date {
    var callListDate: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) {
            return formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(self) {
            return "Вчера"
        }
        return formatted(.dateTime.day().month(.abbreviated))
    }
}
