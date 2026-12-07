import Foundation
import XCTest
@testable import SIPL

final class SIPDiagnosticMonitorTests: XCTestCase {
    func testJournalRedactsSecretsAndWritesJSONLine() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sipl-diagnostics-\(UUID().uuidString)", isDirectory: true)
        let fileURL = directory.appendingPathComponent("events.jsonl")
        defer { try? FileManager.default.removeItem(at: directory) }

        let monitor = SIPDiagnosticMonitor(fileURL: fileURL)
        monitor.record("test.event", details: ["value": "auth_pass=secret password=hunter2"])
        monitor.flush()

        let text = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("test.event"))
        XCTAssertFalse(text.contains("secret"))
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertTrue(text.contains("••••••"))
    }

    func testJournalRotatesAtBoundedSize() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sipl-diagnostics-\(UUID().uuidString)", isDirectory: true)
        let fileURL = directory.appendingPathComponent("events.jsonl")
        let previousURL = directory.appendingPathComponent("events.previous.jsonl")
        defer { try? FileManager.default.removeItem(at: directory) }

        let monitor = SIPDiagnosticMonitor(fileURL: fileURL, maximumBytes: 512)
        for index in 0..<20 {
            monitor.record("rotation.test", details: ["index": String(index), "payload": String(repeating: "x", count: 100)])
        }
        monitor.flush()

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: previousURL.path))
        let size = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber
        XCTAssertLessThanOrEqual(size?.uint64Value ?? .max, 512)
    }

    func testSanitizerHidesSIPAddressesAndPhoneNumbers() {
        let source = "peer=sip:+380501234567@example.com phone=050 123-45-67"
        let result = SIPDiagnosticMonitor.sanitized(source)

        XCTAssertFalse(result.contains("380501234567"))
        XCTAssertFalse(result.contains("050 123-45-67"))
        XCTAssertTrue(result.contains("sip:••••••"))
    }
}
