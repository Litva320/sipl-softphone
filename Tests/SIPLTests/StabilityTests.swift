import CSQLite
import Foundation
import XCTest
@testable import SIPL

@MainActor
private final class TestEngine: SIPEngine {
    var onEvent: ((SIPEngineEvent) -> Void)?
    var isRunning = true
    var starts: [SIPAccountConfiguration] = []
    var hardStops = 0
    var dials: [String] = []
    var dialReplies: [(SIPCommandResult) -> Void] = []
    var muteReplies: [(SIPCommandResult) -> Void] = []
    var answerReplies: [(SIPCommandResult) -> Void] = []
    var pauseStop = false
    var stopContinuation: CheckedContinuation<Void, Never>?
    func start(configuration: SIPAccountConfiguration) { starts.append(configuration); isRunning = true }
    func stop() async {
        if pauseStop { await withCheckedContinuation { stopContinuation = $0 } }
        onEvent?(.stopped(unexpected: false, reason: "stopped"))
    }
    func hardStop() { hardStops += 1; isRunning = false }
    func emergencyStop() { isRunning = false }
    var registrationRefreshes = 0
    func refreshRegistration() { registrationRefreshes += 1 }
    func dial(_ phone: String, completion: @escaping (SIPCommandResult) -> Void) {
        dials.append(phone); dialReplies.append(completion)
    }
    func answer(completion: @escaping (SIPCommandResult) -> Void) { answerReplies.append(completion) }
    var hangups = 0
    func hangup() -> Bool { hangups += 1; return true }
    func setMuted(_ muted: Bool, completion: @escaping (SIPCommandResult) -> Void) { muteReplies.append(completion) }
    func sendDTMF(_ digit: String, completion: @escaping (SIPCommandResult) -> Void) { completion(.success) }
}

@MainActor
final class StabilityTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var model: AppModel?

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sipl-stability-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suite = "sipl-stability-\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() async throws {
        await model?.shutdown()
        model = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    private func settings() -> AppSettings {
        let settings = AppSettings(defaults: defaults, passwordReader: { "test-password" }, passwordWriter: { _ in }, applyLoginSetting: false)
        settings.sipServer = "invalid.example"
        settings.sipUsername = "test"
        settings.outputVolumeGuardEnabled = false
        settings.autoAnswerEnabled = false
        return settings
    }

    private func fixture() -> (AppModel, TestEngine, DatabaseService) {
        let engine = TestEngine()
        let database = DatabaseService(url: directory.appendingPathComponent("test.sqlite3"), busyTimeout: 0)
        let app = AppModel(settings: settings(), database: database, sipEngine: engine, startServices: false)
        model = app
        app.handleSIPEngineEvent(.registered)
        return (app, engine, database)
    }

    private func connected(_ app: AppModel) {
        app.callNumber("+380501112233")
        app.handleSIPEngineEvent(.established)
        XCTAssertEqual(app.call.phase.diagnosticName, "connected")
    }

    func testSingleRefreshFailureRetriesWithoutRestartingEngine() async throws {
        let (app, engine, _) = fixture()
        app.registrationRetryDelay = .milliseconds(10)
        app.registrationGracePeriod = .seconds(5)
        let startsBefore = engine.starts.count

        app.handleSIPEngineEvent(.registrationFailed("503 Service Unavailable"))
        XCTAssertEqual(app.lineStatus, .online)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.registrationRefreshes, 1)

        app.handleSIPEngineEvent(.registered)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(app.lineStatus, .online)
        XCTAssertEqual(engine.starts.count, startsBefore)
        XCTAssertEqual(engine.hardStops, 0)
    }

    func testRegistrationGraceExpiryFallsBackToReconnect() async throws {
        let (app, _, _) = fixture()
        app.registrationRetryDelay = .milliseconds(10)
        app.registrationGracePeriod = .milliseconds(50)

        app.handleSIPEngineEvent(.registrationFailed("408 Request Timeout"))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(app.lineStatus, .error)
        XCTAssertEqual(app.lineStatusDetail, "408 Request Timeout")
    }

    func testRefreshRegisteringDuringGraceKeepsLineOnlineForIncoming() {
        let (app, _, _) = fixture()
        app.registrationRetryDelay = .seconds(5)
        app.registrationGracePeriod = .seconds(10)

        app.handleSIPEngineEvent(.registrationFailed("503 Service Unavailable"))
        app.handleSIPEngineEvent(.registering)
        XCTAssertEqual(app.lineStatus, .online)

        app.handleSIPEngineEvent(.incoming(phone: "+380501112233", displayName: ""))
        XCTAssertEqual(app.call.phase.diagnosticName, "incoming")
    }

    func testIncomingWhileLineUnavailableIsRejected() {
        let (app, engine, _) = fixture()
        app.handleSIPEngineEvent(.registering)
        XCTAssertNotEqual(app.lineStatus, .online)

        app.handleSIPEngineEvent(.incoming(phone: "+380501112233", displayName: ""))
        XCTAssertEqual(app.call.phase.diagnosticName, "idle")
        XCTAssertEqual(engine.hangups, 1)
    }

    func testRingtoneMuteIgnoredWhileAnswerPending() {
        let (app, _, _) = fixture()
        app.handleSIPEngineEvent(.incoming(phone: "+380501112233", displayName: ""))
        app.call.toggleRingtoneMute()
        XCTAssertTrue(app.call.isRingtoneMuted)
        app.call.acceptIncoming()
        app.call.toggleRingtoneMute()
        XCTAssertTrue(app.call.isRingtoneMuted)
    }

    func testVolumeSliderRestartsEngineOnceAfterSettling() async throws {
        let (app, engine, _) = fixture()
        app.volumeApplyDelay = .milliseconds(30)
        let startsBefore = engine.starts.count
        for _ in 0..<10 { app.applyAudioVolumeSettings() }
        XCTAssertEqual(engine.starts.count, startsBefore)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.starts.count, startsBefore + 1)
    }

    func testDialPrefixAppliesToExternalNumbersOnly() {
        let (app, engine, _) = fixture()
        app.settings.dialPrefix = "+38"
        app.callNumber("050 111 22 33")
        XCTAssertEqual(engine.dials, ["+380501112233"])
        app.call.returnToIdle()
        app.callNumber("105")
        XCTAssertEqual(engine.dials, ["+380501112233", "105"])
    }

    func testExistingInstallKeepsUkrainianPrefixNewInstallHasNone() {
        let fresh = settings()
        XCTAssertEqual(fresh.dialPrefix, "")
        let existing = AppSettings(defaults: defaults, passwordReader: { nil }, passwordWriter: { _ in }, applyLoginSetting: false)
        defaults.removeObject(forKey: "dialPrefix")
        let migrated = AppSettings(defaults: defaults, passwordReader: { nil }, passwordWriter: { _ in }, applyLoginSetting: false)
        XCTAssertEqual(existing.dialPrefix, "")
        XCTAssertEqual(migrated.dialPrefix, "+38")
        PhoneNumbering.dialPrefix = ""
    }

    func testCustomSoundsFolderProvidesOptionsAndKeepsSavedChoice() throws {
        let folder = directory.appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("my_ringtone.wav"))
        try Data().write(to: folder.appendingPathComponent("notes.txt"))
        SIPLSound.customDirectoryOverride = folder
        defer { SIPLSound.customDirectoryOverride = nil }

        let options = SIPLSound.options(builtIn: .incomingCalm)
        XCTAssertEqual(options.map(\.id), ["incoming", "my_ringtone", "none"])
        XCTAssertEqual(SIPLSound.resolve(id: "my_ringtone", fallback: .incomingCalm).title, "my ringtone")
        XCTAssertEqual(SIPLSound.resolve(id: "deleted_file", fallback: .incomingCalm), .incomingCalm)
        XCTAssertEqual(SIPLSound.resolve(id: "none", fallback: .incomingCalm), .none)

        defaults.set("my_ringtone", forKey: "incomingCallTone")
        XCTAssertEqual(settings().incomingCallTone.id, "my_ringtone")
    }

    func testSecondFailureDuringGraceFailsImmediately() {
        let (app, _, _) = fixture()
        app.registrationRetryDelay = .seconds(5)
        app.registrationGracePeriod = .seconds(10)

        app.handleSIPEngineEvent(.registrationFailed("503 Service Unavailable"))
        XCTAssertEqual(app.lineStatus, .online)
        app.handleSIPEngineEvent(.registrationFailed("403 Forbidden"))
        XCTAssertEqual(app.lineStatus, .error)
        XCTAssertEqual(app.lineStatusDetail, "403 Forbidden")
    }

    func testRegistrationFailureDuringCallKeepsCallAndDefersRestart() async throws {
        let (app, engine, _) = fixture()
        app.registrationRetryDelay = .milliseconds(10)
        app.registrationGracePeriod = .milliseconds(50)
        connected(app)
        let startsBefore = engine.starts.count

        app.handleSIPEngineEvent(.registrationFailed("401 Unauthorized"))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(app.call.phase.diagnosticName, "connected")
        XCTAssertEqual(engine.starts.count, startsBefore)
        XCTAssertEqual(engine.hardStops, 0)
    }

    func testFailureBeforeRegistrationIsNotGraced() {
        let (app, _, _) = fixture()
        app.handleSIPEngineEvent(.registering)
        app.handleSIPEngineEvent(.registrationFailed("401 Unauthorized"))
        XCTAssertEqual(app.lineStatus, .error)
    }

    func testOutputTailRecordedOnlyForAbnormalEvents() {
        XCTAssertTrue(SIPCoreService.shouldRecordOutputTail(for: .registrationFailed("x")))
        XCTAssertTrue(SIPCoreService.shouldRecordOutputTail(for: .closed(reason: "Connection reset by peer [54]")))
        XCTAssertFalse(SIPCoreService.shouldRecordOutputTail(for: .closed(reason: "Rejected by user")))
        XCTAssertFalse(SIPCoreService.shouldRecordOutputTail(for: .registered))
        XCTAssertEqual(SIPEngineEvent.registrationFailed("403 Forbidden").diagnosticReason, "403 Forbidden")
        XCTAssertNil(SIPEngineEvent.registered.diagnosticReason)
        XCTAssertEqual(EngineConfigWriter.uaregParams(interval: 300), "300 0")
        XCTAssertEqual(EngineConfigWriter.uaregParams(interval: 0), "0 0")
        XCTAssertFalse(SIPDiagnosticMonitor.shared.fileURL.path.contains("/Library/Logs/"))
    }

    func testEngineLossEndsCallOnceAndAllowsNextIncoming() {
        let (app, _, database) = fixture()
        connected(app)
        app.handleSIPEngineEvent(.stopped(unexpected: true, reason: "crash"))
        XCTAssertEqual(app.call.phase, .idle)
        XCTAssertEqual(database.fetchCalls().count, 1)
        XCTAssertEqual(database.fetchCalls().first?.result, .failed)
        app.handleSIPEngineEvent(.closed(reason: "late"))
        XCTAssertEqual(database.fetchCalls().count, 1)
        app.handleSIPEngineEvent(.registered)
        app.handleSIPEngineEvent(.incoming(phone: "+380672223344", displayName: "Test"))
        XCTAssertEqual(app.call.phase.diagnosticName, "incoming")
    }

    func testNetworkLossEndsConnectedCall() async {
        let (app, engine, database) = fixture()
        connected(app)
        await app.handleNetworkPathChange(isAvailable: false)
        XCTAssertEqual(app.call.phase, .idle)
        XCTAssertEqual(engine.hardStops, 1)
        XCTAssertEqual(database.fetchCalls().count, 1)
    }

    func testAudioAndSIPChangesWaitUntilCallEnds() {
        let (app, engine, _) = fixture()
        connected(app)
        app.settings.selectedInputDevice = "new-device"
        app.applyAudioSettings()
        app.applySIPSettings()
        XCTAssertTrue(app.settingsApplyPending)
        XCTAssertTrue(engine.starts.isEmpty)
        XCTAssertEqual(app.call.phase.diagnosticName, "connected")
        app.handleSIPEngineEvent(.closed(reason: "normal"))
        app.resumeDeferredWork()
        XCTAssertEqual(engine.starts.count, 1)
        XCTAssertFalse(app.settingsApplyPending)
    }

    func testReminderDoesNotReplaceActiveCall() {
        let (app, engine, database) = fixture()
        connected(app)
        let firstContact = app.call.phase.contact
        app.handleNotificationAction(.callBack(phone: "+380672223344", reminderID: nil))
        XCTAssertEqual(app.call.phase.contact, firstContact)
        XCTAssertEqual(engine.dials, ["+380501112233"])
        XCTAssertEqual(app.pendingDial?.phone, "+380672223344")
        app.handleSIPEngineEvent(.closed(reason: "normal"))
        app.resumeDeferredWork()
        XCTAssertEqual(database.fetchCalls().first?.phone, "+380501112233")
        XCTAssertEqual(engine.dials, ["+380501112233", "+380672223344"])
    }

    func testCancelQueuedReminderDoesNotDial() {
        let (app, engine, _) = fixture()
        connected(app)
        app.handleNotificationAction(.callBack(phone: "+380672223344", reminderID: nil))
        app.cancelPendingDial()
        app.handleSIPEngineEvent(.closed(reason: "normal"))
        app.resumeDeferredWork()
        XCTAssertEqual(engine.dials.count, 1)
    }

    func testOldStopCannotSetNewLineOffline() async {
        let (app, engine, _) = fixture()
        engine.pauseStop = true
        let stop = Task { await app.setLineAvailability(false) }
        while engine.stopContinuation == nil { await Task.yield() }
        await app.setLineAvailability(true)
        app.handleSIPEngineEvent(.registered)
        engine.pauseStop = false
        engine.stopContinuation?.resume()
        await stop.value
        XCTAssertTrue(app.settings.lineShouldConnect)
        XCTAssertEqual(app.lineStatus, .online)
    }

    func testMuteChangesOnlyAfterConfirmationAndIgnoresOldReply() {
        let (app, engine, _) = fixture()
        connected(app)
        app.call.toggleMute()
        XCTAssertFalse(app.call.isMuted)
        engine.muteReplies[0](.success)
        XCTAssertTrue(app.call.isMuted)
        app.call.toggleMute()
        app.handleSIPEngineEvent(.closed(reason: "normal"))
        app.callNumber("+380672223344")
        app.handleSIPEngineEvent(.established)
        engine.muteReplies[1](.success)
        XCTAssertFalse(app.call.isMuted)
    }

    func testFailedMuteNeverShowsMutedAndRecoversCall() {
        let (app, engine, database) = fixture()
        connected(app)
        app.call.toggleMute()
        engine.muteReplies[0](.uncertain("timeout"))
        XCTAssertFalse(app.call.isMuted)
        XCTAssertEqual(app.call.phase, .idle)
        XCTAssertNotNil(app.operationError)
        XCTAssertEqual(database.fetchCalls().first?.result, .failed)
    }

    func testFailedDialAndAnswerDoNotLeavePhantomCall() {
        let (app, engine, _) = fixture()
        app.callNumber("+380501112233")
        engine.dialReplies[0](.failure("rejected"))
        XCTAssertEqual(app.call.phase, .idle)
        app.handleSIPEngineEvent(.registered)
        app.handleSIPEngineEvent(.incoming(phone: "+380672223344", displayName: "Test"))
        app.call.acceptIncoming()
        app.call.acceptIncoming()
        XCTAssertEqual(engine.answerReplies.count, 1)
        engine.answerReplies[0](.failure("rejected"))
        XCTAssertEqual(app.call.phase, .idle)
    }

    func testDatabaseFailureRetainsLatestDraftAndHistoryForRetry() throws {
        let (app, _, database) = fixture()
        let contact = database.contact(for: "+380501112233")
        var lock: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("test.sqlite3").path, &lock), SQLITE_OK)
        defer { sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        var draft = contact
        draft.note = "first"
        database.save(draft)
        draft.note = "latest"
        database.save(draft)
        connected(app)
        app.handleSIPEngineEvent(.closed(reason: "normal"))
        XCTAssertTrue(database.hasPendingWrites)
        XCTAssertNotNil(app.storageError)
        XCTAssertEqual(database.contact(for: "+380501112233").note, "latest")
        XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        app.retrySaving()
        XCTAssertFalse(database.hasPendingWrites)
        XCTAssertNil(app.storageError)
        XCTAssertEqual(database.fetchContacts().first?.note, "latest")
        XCTAssertEqual(database.fetchCalls().count, 1)
        app.retrySaving()
        XCTAssertEqual(database.fetchCalls().count, 1)
    }

    func testPasswordSaveFailureIsVisibleAndRetryKeepsDraft() {
        var fail = true
        var stored = "old"
        let settings = AppSettings(defaults: defaults, passwordReader: { stored }, passwordWriter: {
            if fail { throw KeychainStore.Failure(status: -1) }
            stored = $0
        }, applyLoginSetting: false)
        settings.sipPassword = "new"
        XCTAssertEqual(stored, "old")
        XCTAssertEqual(settings.sipPassword, "new")
        XCTAssertNotNil(settings.passwordPersistenceError)
        fail = false
        settings.retryPasswordPersistence()
        XCTAssertEqual(stored, "new")
        XCTAssertNil(settings.passwordPersistenceError)
    }

    func testPasswordReadFailureDoesNotWriteEmptyPassword() {
        var fail = true
        var writes: [String] = []
        let settings = AppSettings(defaults: defaults, passwordReader: {
            if fail { throw KeychainStore.Failure(status: -1) }
            return "existing"
        }, passwordWriter: { writes.append($0) }, applyLoginSetting: false)
        XCTAssertNotNil(settings.passwordPersistenceError)
        XCTAssertTrue(writes.isEmpty)
        settings.retryPasswordPersistence()
        XCTAssertTrue(writes.isEmpty)
        fail = false
        settings.retryPasswordPersistence()
        XCTAssertEqual(settings.sipPassword, "existing")
        XCTAssertFalse(writes.contains(""))
    }

    func testBoundedParserRejectsUnboundedPrefixAndOversize() {
        for input in [Data(repeating: 65, count: 1024 * 1024), Data("9999999".utf8), Data("262145:".utf8), Data("2:ab!".utf8)] {
            var buffer = input
            XCTAssertThrowsError(try CtrlTcpProtocol.extractFrames(from: &buffer))
            XCTAssertTrue(buffer.isEmpty)
        }
    }

    func testBoundedParserHandlesEverySplitAndUTF8ByteLength() throws {
        let payload = Data("Привет".utf8)
        let frame = Data("\(payload.count):".utf8) + payload + Data(",".utf8)
        let stream = frame + frame
        for split in 0...stream.count {
            var buffer = Data(stream.prefix(split))
            var frames = try CtrlTcpProtocol.extractFrames(from: &buffer)
            buffer.append(contentsOf: stream.dropFirst(split))
            frames += try CtrlTcpProtocol.extractFrames(from: &buffer)
            XCTAssertEqual(frames, [payload, payload])
            XCTAssertTrue(buffer.isEmpty)
        }
    }
    func testExplicitMuteRejectionKeepsConfirmedStateAndCall() {
        let (app, engine, _) = fixture()
        connected(app)
        app.call.toggleMute()
        engine.muteReplies[0](.failure("rejected"))
        XCTAssertFalse(app.call.isMuted)
        XCTAssertEqual(app.call.phase.diagnosticName, "connected")
        XCTAssertNotNil(app.operationError)
    }

    func testOldRecoveryDoesNotRestartNewConnection() async {
        let (app, engine, _) = fixture()
        connected(app)
        engine.pauseStop = true
        app.call.toggleMute()
        engine.muteReplies[0](.uncertain("timeout"))
        while engine.stopContinuation == nil { await Task.yield() }
        await app.setLineAvailability(true)
        app.handleSIPEngineEvent(.registered)
        let startCount = engine.starts.count
        engine.pauseStop = false
        engine.stopContinuation?.resume()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(app.lineStatus, .online)
        XCTAssertEqual(engine.starts.count, startCount)
    }

    func testUnavailableDatabaseRetryReopensAndSavesDraft() throws {
        let blocked = directory.appendingPathComponent("blocked")
        try Data("file".utf8).write(to: blocked)
        let database = DatabaseService(url: blocked.appendingPathComponent("db.sqlite3"), busyTimeout: 0)
        var contact = database.contact(for: "+380501112233")
        contact.note = "unsaved draft"
        database.save(contact)
        XCTAssertNotNil(database.writeError)
        XCTAssertTrue(database.hasPendingWrites)
        try FileManager.default.removeItem(at: blocked)
        database.retryPendingWrites()
        XCTAssertNil(database.writeError)
        XCTAssertEqual(database.fetchContacts().first?.note, "unsaved draft")
    }

    func testBoundedParserAcceptsMaximumFrameAndRejectsNegativeLength() throws {
        let payload = Data(repeating: 65, count: 256 * 1024)
        var frame = Data("262144:".utf8) + payload + Data(",".utf8)
        XCTAssertEqual(try CtrlTcpProtocol.extractFrames(from: &frame), [payload])
        XCTAssertTrue(frame.isEmpty)
        var negative = Data("-1:".utf8)
        XCTAssertThrowsError(try CtrlTcpProtocol.extractFrames(from: &negative))
        XCTAssertTrue(negative.isEmpty)
    }

    private var incompleteConfiguration: SIPAccountConfiguration {
        SIPAccountConfiguration(server: "", domain: "", port: "", username: "", authID: "", displayName: "",
                                password: "", outboundProxy: "", transport: .automatic, dtmfMode: .automatic,
                                stunServer: "", inputDevice: "", outputDevice: "", inputGain: 1, outputGain: 1)
    }

    func testCoreStopInvalidatesQueuedLaunches() async {
        let core = SIPCoreService()
        var events: [SIPEngineEvent] = []
        core.onEvent = { events.append($0) }
        for _ in 0..<20 { core.start(configuration: incompleteConfiguration) }
        await core.stop()
        XCTAssertEqual(events, [.stopped(unexpected: false, reason: "Офлайн")])
        XCTAssertFalse(core.isRunning)
    }

    func testCoreHardStopInvalidatesQueuedLaunches() async {
        let core = SIPCoreService()
        var failures = 0
        core.onEvent = { if case .registrationFailed = $0 { failures += 1 } }
        core.start(configuration: incompleteConfiguration)
        core.hardStop()
        await core.stop()
        XCTAssertEqual(failures, 0)
        XCTAssertFalse(core.isRunning)
    }

    func testShutdownStoresActiveCallAndReportsWriteFailure() async {
        let (app, _, database) = fixture()
        connected(app)
        var lock: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("test.sqlite3").path, &lock), SQLITE_OK)
        defer { sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        await app.shutdown()
        XCTAssertTrue(app.hasUnsavedChanges)
        XCTAssertEqual(app.call.phase, .idle)
        XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        app.retrySaving()
        XCTAssertFalse(app.hasUnsavedChanges)
        XCTAssertEqual(database.fetchCalls().first?.result, .completed)
    }

}
