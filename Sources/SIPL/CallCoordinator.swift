import Foundation
import SwiftUI

/// Состояние одного звонка: фазы (набор, входящий, разговор), таймеры,
/// микрофон, DTMF, уровни звука и запись в историю. Ядро сообщает события
/// через AppModel, а команды уходят в SIPEngine напрямую.
@MainActor
final class CallCoordinator: ObservableObject {
    @Published private(set) var phase: CallPhase = .idle {
        didSet {
            SIPDiagnosticMonitor.shared.record(
                "call.phase.changed",
                details: ["from": oldValue.diagnosticName, "to": phase.diagnosticName]
            )
            onPhaseChanged?()
        }
    }
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var dialingElapsed: TimeInterval = 0
    @Published var dialText = ""
    @Published private(set) var isMuted = false
    @Published private(set) var connectionQuality: ConnectionQuality = .unavailable
    @Published private(set) var isRingtoneMuted = false
    @Published private(set) var diagnostics = CallDiagnostics()
    @Published var diagnosticsExpanded = false
    @Published private(set) var lastDTMFDigit: String?
    @Published private(set) var audioLevel: Double = 0
    @Published private(set) var transmitAudioLevel: Double = 0
    @Published private(set) var receiveAudioLevel: Double = 0
    @Published private(set) var transmitSpectrum: [Double] = []
    @Published private(set) var receiveSpectrum: [Double] = []
    @Published var noteEditorFocused = false {
        didSet { onInteractionChanged?() }
    }

    var onActionError: ((String) -> Void)?
    private var callSessionID = UUID()
    private var muteRequestID: UUID?
    private var answerPending = false

    var onHistoryChanged: ((CallRecord) -> Void)?
    var onIncomingCall: ((Contact) -> Void)?
    var onIncomingCallAnswered: (() -> Void)?
    var onCallAnsweredOrEnded: (() -> Void)?
    var onPhaseChanged: (() -> Void)?
    var onInteractionChanged: (() -> Void)?
    var onCallStateRecoveryNeeded: (() -> Void)?

    private let database: DatabaseService
    private let settings: AppSettings
    private let sipEngine: any SIPEngine
    private let tonePlayer = CallTonePlayer()
    private var ticker: Task<Void, Never>?
    private var transitionTask: Task<Void, Never>?
    private var hangupWatchdog: Task<Void, Never>?
    private var pendingEndResult: CallResult?
    private var startedAt: Date?
    private var connectedAt: Date?
    private var direction: CallDirection = .outgoing

    init(database: DatabaseService, settings: AppSettings, sipEngine: any SIPEngine) {
        self.database = database
        self.settings = settings
        self.sipEngine = sipEngine
    }

    deinit {
        ticker?.cancel()
        transitionTask?.cancel()
        hangupWatchdog?.cancel()
    }

    func startOutgoing(to contact: Contact) {
        guard settings.lineShouldConnect, case .idle = phase else { return }
        resetTransientState()
        direction = .outgoing
        startedAt = Date()
        phase = .dialing(contact, startedAt: startedAt!)
        startTicker()
        let session = callSessionID
        sipEngine.dial(contact.phone) { [weak self] result in
            guard let self, self.callSessionID == session else { return }
            if let reason = result.errorMessage {
                self.onActionError?("Не удалось начать звонок: " + reason)
                self.handleEngineUnavailable(reason: reason)
                self.onCallStateRecoveryNeeded?()
            }
        }
    }

    func handleIncoming(_ contact: Contact) {
        // Baresip is configured with call_max_calls=1 and answers a second
        // INVITE with SIP 486. Never send a generic hangup here: it could
        // terminate the outgoing or connected call that is already active.
        guard case .idle = phase else { return }
        resetTransientState()
        direction = .incoming
        startedAt = Date()
        phase = .incoming(contact)
        tonePlayer.play(settings.incomingCallTone, volume: settings.effectiveToneVolume, repeats: true)
        onIncomingCall?(contact)
        if settings.autoAnswerEnabled {
            transitionTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(self?.settings.autoAnswerDelay ?? 1))
                guard !Task.isCancelled else { return }
                self?.acceptIncoming()
            }
        }
    }

    func acceptIncoming() {
        guard case .incoming = phase, !answerPending, pendingEndResult == nil else { return }
        answerPending = true
        transitionTask?.cancel()
        tonePlayer.stop()
        let session = callSessionID
        transitionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.callSessionID == session,
                  case .incoming = self.phase else { return }
            self.answerFailed("Нет подтверждения соединения")
        }
        sipEngine.answer { [weak self] result in
            guard let self, self.callSessionID == session,
                  case .incoming = self.phase else { return }
            if let reason = result.errorMessage { self.answerFailed(reason) }
        }
    }

    private func answerFailed(_ reason: String) {
        onActionError?("Не удалось принять звонок: " + reason)
        handleEngineUnavailable(reason: reason)
        onCallStateRecoveryNeeded?()
    }

    func handleEngineUnavailable(reason: String) {
        guard let contact = phase.contact else { return }
        SIPDiagnosticMonitor.shared.record("call.engine_unavailable", details: ["reason": reason])
        finish(contact: contact, result: pendingEndResult ?? .failed)
    }

    func endForShutdown() {
        guard let contact = phase.contact else { return }
        let result: CallResult = switch phase {
        case .connected: .completed
        case .incoming: .rejected
        case .dialing: .cancelled
        case .idle: .failed
        }
        finish(contact: contact, result: pendingEndResult ?? result)
    }

    func rejectIncoming() {
        guard case let .incoming(contact) = phase else { return }
        requestHangup(contact: contact, result: .rejected, action: "reject")
    }

    func cancelOrHangup() {
        switch phase {
        case .idle: break
        case let .incoming(contact):
            requestHangup(contact: contact, result: .rejected, action: "hangup_incoming")
        case let .dialing(contact, _):
            requestHangup(contact: contact, result: .cancelled, action: "cancel_outgoing")
        case let .connected(contact, _):
            requestHangup(contact: contact, result: .completed, action: "hangup_connected")
        }
    }

    func toggleMute() {
        guard case .connected = phase, muteRequestID == nil else { return }
        let requested = !isMuted
        let request = UUID()
        let session = callSessionID
        muteRequestID = request
        sipEngine.setMuted(requested) { [weak self] result in
            guard let self, self.callSessionID == session, self.muteRequestID == request else { return }
            self.muteRequestID = nil
            switch result {
            case .success:
                self.isMuted = requested
                if requested { self.transmitAudioLevel = 0; self.transmitSpectrum = [] }
            case let .failure(reason):
                self.onActionError?("Не удалось изменить состояние микрофона: " + reason)
            case let .uncertain(reason):
                self.onActionError?("Состояние микрофона не подтверждено: " + reason)
                // A timeout may mean the command executed but its reply was lost.
                // Tear down the uncertain call instead of showing a false state.
                self.handleEngineUnavailable(reason: reason)
                self.onCallStateRecoveryNeeded?()
            }
        }
    }

    func toggleRingtoneMute() {
        guard case .incoming = phase, !answerPending else { return }
        isRingtoneMuted.toggle()
        if isRingtoneMuted { tonePlayer.stop() }
        else { tonePlayer.play(settings.incomingCallTone, volume: settings.effectiveToneVolume, repeats: true) }
        SIPDiagnosticMonitor.shared.record(
            "call.ringtone.local_mute",
            details: ["muted": String(isRingtoneMuted)]
        )
    }

    func sendDTMF(_ digit: String) {
        guard case .connected = phase else { return }
        let session = callSessionID
        sipEngine.sendDTMF(digit) { [weak self] result in
            guard let self, self.callSessionID == session else { return }
            if let reason = result.errorMessage { self.onActionError?("Тон не отправлен: " + reason) }
        }
        lastDTMFDigit = digit
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard self?.callSessionID == session else { return }
            self?.lastDTMFDigit = nil
        }
    }

    func appendDialDigit(_ digit: String) {
        dialText.append(digit)
    }

    func removeLastDialDigit() {
        guard !dialText.isEmpty else { return }
        dialText.removeLast()
    }

    func returnToIdle() {
        tonePlayer.stop()
        ticker?.cancel()
        transitionTask?.cancel()
        hangupWatchdog?.cancel()
        hangupWatchdog = nil
        pendingEndResult = nil
        phase = .idle
        resetTransientState()
    }

    func handleEngineEstablished() {
        guard pendingEndResult == nil else {
            SIPDiagnosticMonitor.shared.record("call.established_after_hangup_request")
            _ = sipEngine.hangup()
            return
        }
        connect()
    }

    func handleEngineClosed(reason: String) {
        SIPDiagnosticMonitor.shared.record(
            "call.closed.confirmed",
            details: ["phase": phase.diagnosticName, "reason": reason]
        )
        let requestedResult = pendingEndResult
        switch phase {
        case let .incoming(contact): finish(contact: contact, result: requestedResult ?? .missed)
        case let .dialing(contact, _): finish(contact: contact, result: requestedResult ?? .noAnswer)
        case let .connected(contact, _): finish(contact: contact, result: requestedResult ?? .completed)
        case .idle: break
        }
    }

    func updateDiagnostics(latencyMs: Int, jitterMs: Int, packetLossPercent: Double) {
        guard case .connected = phase else { return }
        let loss = packetLossPercent.isFinite ? min(100, max(0, packetLossPercent)) : 0
        let latency = max(0, latencyMs)
        let jitter = max(0, jitterMs)
        diagnostics = CallDiagnostics(
            codec: "G.711",
            latencyMs: latency,
            jitterMs: jitter,
            packetLossPercent: loss
        )
        if loss >= 5 || latency >= 350 || jitter >= 50 { connectionQuality = .poor }
        else if loss >= 2 || latency >= 220 || jitter >= 30 { connectionQuality = .fair }
        else if loss >= 0.5 || latency >= 120 || jitter >= 15 { connectionQuality = .good }
        else { connectionQuality = .excellent }
    }

    func updateAudioLevel(transmit: Bool, level: Double) {
        guard case .connected = phase else { return }
        let normalized = min(1, max(0, level))
        if transmit {
            guard !isMuted else { return }
            transmitAudioLevel = normalized
        } else {
            receiveAudioLevel = normalized
        }
        audioLevel = max(transmitAudioLevel, receiveAudioLevel)
    }

    func updateAudioSpectrum(transmit: Bool, bands: [Double]) {
        guard case .connected = phase, !bands.isEmpty else { return }
        let normalized = bands.map { min(1, max(0, $0)) }
        let level = normalized.max() ?? 0
        if transmit {
            guard !isMuted else { return }
            transmitSpectrum = normalized
            transmitAudioLevel = level
        } else {
            receiveSpectrum = normalized
            receiveAudioLevel = level
        }
        audioLevel = max(transmitAudioLevel, receiveAudioLevel)
    }

    private func connect() {
        switch phase {
        case let .incoming(contact):
            transitionTask?.cancel()
            connectedAt = Date()
            phase = .connected(contact, connectedAt: connectedAt!)
            connectionQuality = .excellent
            diagnostics = CallDiagnostics()
            onIncomingCallAnswered?()
            onCallAnsweredOrEnded?()
            startTicker()
        case let .dialing(contact, _):
            transitionTask?.cancel()
            connectedAt = Date()
            phase = .connected(contact, connectedAt: connectedAt!)
            connectionQuality = .excellent
            diagnostics = CallDiagnostics()
            if direction == .outgoing {
                tonePlayer.play(settings.answeredCallTone, volume: settings.effectiveToneVolume)
            }
            onCallAnsweredOrEnded?()
            startTicker()
        default: break
        }
    }

    private func finish(contact: Contact, result: CallResult) {
        tonePlayer.stop()
        ticker?.cancel()
        transitionTask?.cancel()
        let endedAt = Date()
        let duration = connectedAt.map { endedAt.timeIntervalSince($0) } ?? 0
        let finalResult: CallResult = result == .cancelled && direction == .outgoing && connectedAt == nil ? .noAnswer : result
        let record = CallRecord(
            id: UUID(),
            contactID: contact.id,
            phone: contact.phone,
            displayName: contact.displayName,
            direction: direction,
            result: finalResult,
            startedAt: startedAt ?? endedAt,
            answeredAt: connectedAt,
            endedAt: endedAt,
            duration: duration
        )
        database.save(record)
        onHistoryChanged?(record)
        onCallAnsweredOrEnded?()
        returnToIdle()
    }

    private func requestHangup(contact: Contact, result: CallResult, action: String) {
        transitionTask?.cancel()
        tonePlayer.stop()
        if pendingEndResult == nil { pendingEndResult = result }
        let sent = sipEngine.hangup()
        SIPDiagnosticMonitor.shared.record(
            "call.hangup.requested",
            details: ["action": action, "command_sent": String(sent), "phase": phase.diagnosticName]
        )
        guard hangupWatchdog == nil else { return }

        ticker?.cancel()
        hangupWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2_500))
            guard !Task.isCancelled, let self, self.pendingEndResult != nil else { return }
            let retrySent = self.sipEngine.hangup()
            SIPDiagnosticMonitor.shared.record(
                "call.hangup.retried",
                details: ["command_sent": String(retrySent), "phase": self.phase.diagnosticName]
            )

            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self.pendingEndResult != nil else { return }
            let finalResult = self.pendingEndResult ?? result
            SIPDiagnosticMonitor.shared.record(
                "call.hangup.confirmation_timeout",
                details: ["phase": self.phase.diagnosticName]
            )
            self.finish(contact: contact, result: finalResult)
            self.onCallStateRecoveryNeeded?()
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                switch self.phase {
                case .dialing:
                    self.dialingElapsed = Date().timeIntervalSince(self.startedAt ?? Date())
                    if self.dialingElapsed >= self.settings.outgoingTimeout,
                       case let .dialing(contact, _) = self.phase {
                        self.requestHangup(contact: contact, result: .noAnswer, action: "outgoing_timeout")
                        return
                    }
                case .connected:
                    self.elapsed = Date().timeIntervalSince(self.connectedAt ?? Date())
                    // Baresip reports levels in short bursts. A gentle decay keeps
                    // the meters readable between reports without making up speech.
                    let halfTickDecay = pow(0.84, 0.5)
                    self.receiveAudioLevel *= halfTickDecay
                    self.transmitAudioLevel *= halfTickDecay
                    self.audioLevel = max(self.transmitAudioLevel, self.receiveAudioLevel)
                default:
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func resetTransientState() {
        callSessionID = UUID()
        muteRequestID = nil
        answerPending = false
        elapsed = 0
        dialingElapsed = 0
        isMuted = false
        isRingtoneMuted = false
        connectionQuality = .unavailable
        diagnosticsExpanded = false
        lastDTMFDigit = nil
        audioLevel = 0
        transmitAudioLevel = 0
        receiveAudioLevel = 0
        transmitSpectrum = []
        receiveSpectrum = []
        noteEditorFocused = false
        startedAt = nil
        connectedAt = nil
    }
}
