import Foundation

/// Локальный ограниченный журнал для разбора рассинхронизации SIPL, baresip и АТС.
final class SIPDiagnosticMonitor: @unchecked Sendable {
    static let shared = SIPDiagnosticMonitor()

    let fileURL: URL
    private let previousFileURL: URL
    private let maximumBytes: UInt64
    private let queue = DispatchQueue(label: "ru.sipl.mac.sip-diagnostics", qos: .utility)

    init(fileURL: URL? = nil, maximumBytes: UInt64 = 2 * 1_024 * 1_024) {
        let resolvedURL = fileURL ?? Self.defaultFileURL()
        self.fileURL = resolvedURL
        self.previousFileURL = resolvedURL
            .deletingPathExtension()
            .appendingPathExtension("previous.jsonl")
        self.maximumBytes = max(512, maximumBytes)
    }

    func record(_ event: String, details: [String: String] = [:]) {
        let object: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "event": Self.sanitized(event),
            "details": details.mapValues(Self.sanitized)
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        let payload = data
        queue.async { [self, payload] in append(payload) }
    }

    func flush() {
        queue.sync {}
    }

    static func sanitized(_ text: String) -> String {
        var value = String(text.prefix(1_000))
        value = value.replacingOccurrences(
            of: #"auth_pass=(\"(?:\\.|[^\"])*\"|[^;\s>]+)"#,
            with: "auth_pass=••••••",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"(?i)(password|passwd|token|secret)\s*[:=]\s*[^\s,;}]+"#,
            with: "$1=••••••",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"(?i)sips?:[^\s,;>]+"#,
            with: "sip:••••••",
            options: .regularExpression
        )
        value = value.replacingOccurrences(
            of: #"\+?\d[\d\s().-]{6,}\d"#,
            with: "••••••",
            options: .regularExpression
        )
        return value
    }

    static func peerTag(_ peer: String) -> String {
        let digits = peer.filter(\.isNumber)
        if !digits.isEmpty { return "…\(digits.suffix(4))" }
        return String(peer.prefix(32))
    }

    private static func defaultFileURL() -> URL {
        // Тесты не должны писать в рабочий журнал фонера на этом Mac.
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("sipl-test-logs", isDirectory: true)
                .appendingPathComponent("sip-events.jsonl")
        }
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return library
            .appendingPathComponent("Logs/SIPL", isDirectory: true)
            .appendingPathComponent("sip-events.jsonl")
    }

    private func append(_ data: Data) {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let size = (try? manager.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
            if size + UInt64(data.count) > maximumBytes {
                try? manager.removeItem(at: previousFileURL)
                if manager.fileExists(atPath: fileURL.path) {
                    try manager.moveItem(at: fileURL, to: previousFileURL)
                }
            }
            if !manager.fileExists(atPath: fileURL.path) {
                manager.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            // Диагностика никогда не должна влиять на звонки.
        }
    }
}
