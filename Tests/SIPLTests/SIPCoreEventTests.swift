import XCTest
import Foundation
@testable import SIPL

@MainActor
final class SIPCoreEventTests: XCTestCase {
    func testListCallsResponseExtractsActiveCallCount() {
        let response = "\nUser-Agent: operator@example.com\n--- Active calls (2) ---\n"

        XCTAssertEqual(CtrlTcpProtocol.activeCallCount(fromListCallsResponse: response), 2)
        XCTAssertNil(CtrlTcpProtocol.activeCallCount(fromListCallsResponse: "no call summary"))
    }

    func testPrefixedNumbersNormalizeToInternationalFormat() {
        XCTAssertEqual(normalizePhone("+380 50 123 45 67", prefix: "+38"), "+380501234567")
        XCTAssertEqual(normalizePhone("380501234567", prefix: "+38"), "+380501234567")
        XCTAssertEqual(normalizePhone("050 123 45 67", prefix: "+38"), "+380501234567")
        XCTAssertEqual(normalizePhone("(050) 123-45-67", prefix: "+38"), "+380501234567")
    }

    func testDialablePhoneAcceptsServerFormats() {
        XCTAssertEqual(dialablePhone("00380501234567", prefix: "+38"), "+380501234567")
        XCTAssertEqual(dialablePhone("Sales-380501234567", prefix: "+38"), "+380501234567")
        XCTAssertEqual(dialablePhone("Line2-380501234567", prefix: "+38"), "+380501234567")
        XCTAssertEqual(dialablePhone("sip:380501234567@pbx.example;user=phone", prefix: "+38"), "+380501234567")
        XCTAssertEqual(dialablePhone("tel:+380501234567;ext=123", prefix: "+38"), "+380501234567")
        XCTAssertEqual(dialablePhone("+48 123 456 789", prefix: "+38"), "+48123456789")
    }

    func testInternalAndServiceNumbersAreDialedAsIs() {
        XCTAssertEqual(dialablePhone("105", prefix: "+38"), "105")
        XCTAssertEqual(dialablePhone("*100#", prefix: "+38"), "*100#")
        XCTAssertEqual(dialablePhone("sip:1001@pbx.example", prefix: "+38"), "1001")
        XCTAssertNil(dialablePhone("anonymous", prefix: "+38"))
        XCTAssertNil(dialablePhone("", prefix: "+38"))
    }

    func testEmptyPrefixDialsDigitsUnchanged() {
        XCTAssertEqual(dialablePhone("050 123 45 67", prefix: ""), "0501234567")
        XCTAssertEqual(dialablePhone("+380501234567", prefix: ""), "+380501234567")
    }

    func testPrefixWithoutPlusIsPrependedLiterally() {
        XCTAssertEqual(dialablePhone("0501234567", prefix: "9"), "90501234567")
    }

    func testPhoneLabelIsShownButNotDialed() {
        XCTAssertEqual(phoneLabel("Sales-380501234567"), "Sales")
        XCTAssertEqual(phoneLabel("Line2-380501234567"), "Line2")
        XCTAssertEqual(phoneLabel("sip:Sales-380501234567@10.0.0.1;user=phone"), "Sales")
        XCTAssertNil(phoneLabel("+380501234567"))
        XCTAssertNil(phoneLabel("00380501234567"))
        XCTAssertNil(phoneLabel("anonymous"))
    }

    func testDisplayKeepsDigitsTogether() {
        XCTAssertEqual(displayPhoneNumber("380501234567", prefix: "+38"), "+380501234567")
        XCTAssertEqual(displayPhoneNumber("050 123 45 67", prefix: "+38"), "+380501234567")
    }

    func testRegistrationEvent() {
        let event = CtrlTcpProtocol.decodeEventObject([
            "event": true,
            "type": "REGISTER_OK"
        ])
        XCTAssertEqual(event, .registered)
    }

    func testIncomingCallCleansSIPURI() {
        let event = CtrlTcpProtocol.decodeEventObject([
            "event": true,
            "type": "CALL_INCOMING",
            "peeruri": "sip:+380501234567@pbx.example.com;transport=udp",
            "peerdisplayname": "Абонент"
        ])
        XCTAssertEqual(event, .incoming(phone: "+380501234567", displayName: "Абонент"))
    }

    func testSIPMessage() {
        let event = CtrlTcpProtocol.decodeEventObject([
            "message": true,
            "from": "sip:asterisk@pbx.example.com",
            "body": "Не зафиксирована причина звонка!"
        ])
        XCTAssertEqual(event, .message(sender: "asterisk", body: "Не зафиксирована причина звонка!"))
    }

    func testCallDiagnostics() {
        let event = CtrlTcpProtocol.decodeEventObject([
            "event": true,
            "type": "CALL_RTCP",
            "rtcp_stats": [
                "rtt": 80_000,
                "rx": ["sent": 95, "lost": 5, "jit": 7_000]
            ]
        ])
        XCTAssertEqual(event, .diagnostics(latencyMs: 80, jitterMs: 7, packetLossPercent: 5))
    }

    func testAudioLevel() {
        let event = CtrlTcpProtocol.decodeEventObject([
            "event": true,
            "type": "VU_TX_REPORT",
            "param": "-30.00"
        ])
        XCTAssertEqual(event, .audioLevel(transmit: true, level: 0.5))
    }

    func testAudioSpectrumPacketDecodesQuantizedBands() {
        let packet = Data([
            0x53, 0x50, 0x4c, 0x56, // SPLV
            0x01,                   // protocol version
            0x00,                   // receive direction
            0x03, 0x00,             // three bands
            0x00, 0x00,             // 0.0
            0xff, 0x7f,             // approximately 0.5
            0xff, 0xff              // 1.0
        ])

        let decoded = CtrlTcpProtocol.decodeAudioSpectrumPacket(packet)
        XCTAssertEqual(decoded?.transmit, false)
        XCTAssertEqual(decoded?.bands.count, 3)
        XCTAssertEqual(decoded?.bands[0] ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(decoded?.bands[1] ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded?.bands[2] ?? -1, 1, accuracy: 0.0001)
    }

    func testEnginePIDFileRoundTripAndOwnership() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sipl-engine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pidFileURL = SIPLEngineProcessGuard.pidFileURL(in: directory)
        try SIPLEngineProcessGuard.record(pid: 12345, at: pidFileURL)

        XCTAssertEqual(SIPLEngineProcessGuard.readPID(at: pidFileURL), 12345)
        SIPLEngineProcessGuard.clearIfOwned(pid: 54321, at: pidFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pidFileURL.path))

        SIPLEngineProcessGuard.clearIfOwned(pid: 12345, at: pidFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFileURL.path))
    }

    func testEnginePIDParserRejectsInvalidValues() {
        XCTAssertEqual(SIPLEngineProcessGuard.parsePID(" 12345\n"), 12345)
        XCTAssertNil(SIPLEngineProcessGuard.parsePID("0"))
        XCTAssertNil(SIPLEngineProcessGuard.parsePID("not-a-pid"))
    }

    func testEngineProcessCleanupIgnoresUnrelatedProcesses() async throws {
        let pidFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sipl-no-process-\(UUID().uuidString).pid")

        let isClear = await SIPLEngineProcessGuard.cleanupStaleProcesses(
            executablePath: "/private/tmp/sipl-no-such-baresip-\(UUID().uuidString)",
            pidFileURL: pidFileURL,
            timeout: 0
        )
        XCTAssertTrue(isClear)
    }

    /// Регрессия: буфер перечисления процессов был в 4 раза меньше нужного,
    /// из-за чего список молча усекался и «сироты»-движки не находились.
    func testRunningProcessesIncludesOwnProcess() {
        let ownPID = Int32(ProcessInfo.processInfo.processIdentifier)
        XCTAssertTrue(SIPLEngineProcessGuard.runningProcesses().contains { $0.pid == ownPID })
    }

    func testIsProcessAliveDistinguishesLivingAndMissingPIDs() {
        XCTAssertTrue(SIPLEngineProcessGuard.isProcessAlive(Int32(ProcessInfo.processInfo.processIdentifier)))
        XCTAssertFalse(SIPLEngineProcessGuard.isProcessAlive(.max))
        XCTAssertFalse(SIPLEngineProcessGuard.isProcessAlive(0))
    }

    /// Регрессия защиты от переиспользования PID: PID-файл указывает на живой
    /// процесс с чужим именем — его нельзя трогать.
    func testCleanupSparesLiveProcessWithDifferentName() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sipl-pid-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pidFileURL = SIPLEngineProcessGuard.pidFileURL(in: directory)
        try SIPLEngineProcessGuard.record(pid: Int32(ProcessInfo.processInfo.processIdentifier), at: pidFileURL)

        let isClear = await SIPLEngineProcessGuard.cleanupStaleProcesses(
            executablePath: "/private/tmp/sipl-no-such-baresip-\(UUID().uuidString)",
            pidFileURL: pidFileURL,
            timeout: 0
        )
        XCTAssertTrue(isClear)
        XCTAssertEqual(SIPLEngineProcessGuard.readPID(at: pidFileURL), nil, "PID-файл должен быть убран после чистки")
    }

    func testNetstringFramesParseFromStream() throws {
        let payload = Data("{\"event\":true}".utf8)
        var frame = Data("\(payload.count):".utf8)
        frame.append(payload)
        frame.append(44)

        var buffer = frame + frame
        let frames = try CtrlTcpProtocol.extractFrames(from: &buffer)
        XCTAssertEqual(frames, [payload, payload])
        XCTAssertTrue(buffer.isEmpty)
    }

    func testNetstringParserWaitsForIncompleteFrame() throws {
        var buffer = Data("5:hel".utf8)
        let frames = try CtrlTcpProtocol.extractFrames(from: &buffer)
        XCTAssertTrue(frames.isEmpty)
        XCTAssertEqual(buffer, Data("5:hel".utf8))
    }

    func testNetstringParserRejectsAbsurdDeclaredLength() {
        let payload = Data("ok".utf8)
        let goodFrame = CtrlTcpProtocol.encodeFrame(payload)

        // Заявлена гигантская длина: поток считается битым, соединение переоткрывается.
        var buffer = Data("99999999999:".utf8) + goodFrame
        XCTAssertThrowsError(try CtrlTcpProtocol.extractFrames(from: &buffer))
        XCTAssertTrue(buffer.isEmpty)
    }

    func testEngineConfigKeepsControlPortOnLocalhostAndQuotesSecrets() {
        let configuration = SIPAccountConfiguration(
            server: "pbx.example", domain: "", port: "5060", username: "1001", authID: "",
            displayName: "", password: "pa\"ss", outboundProxy: "", transport: .udp,
            dtmfMode: .rfc2833, stunServer: "", inputDevice: "", outputDevice: "",
            inputGain: 1, outputGain: 0.5
        )
        let config = EngineConfigWriter.configFile(
            configuration: configuration, modulePath: "/m", audioPath: "/a", controlPort: 54_444
        )
        XCTAssertTrue(config.contains("ctrl_tcp_listen 127.0.0.1:54444"))
        XCTAssertTrue(config.contains("call_max_calls 1"))
        XCTAssertTrue(config.contains("sipl_audio_output_gain 0.5000"))

        let aor = EngineConfigWriter.accountAOR(configuration)
        XCTAssertTrue(aor.hasPrefix("<sip:1001@pbx.example:5060;transport=udp>"))
        XCTAssertTrue(aor.contains(#"auth_pass="pa\"ss""#))
    }

    func testProcessListingFindsCurrentProcessByName() {
        let name = ProcessInfo.processInfo.processName
        XCTAssertFalse(SIPLEngineProcessGuard.processIDs(runningExecutableNamed: name).isEmpty)
    }
}
