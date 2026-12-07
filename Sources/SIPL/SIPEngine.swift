import Foundation

struct SIPAccountConfiguration: Equatable {
    var server: String
    var domain: String
    var port: String
    var username: String
    var authID: String
    var displayName: String
    var password: String
    var outboundProxy: String
    var transport: SIPTransport
    var dtmfMode: DTMFMode
    var stunServer: String
    var inputDevice: String
    var outputDevice: String
    var inputGain: Double
    var outputGain: Double

    var isComplete: Bool {
        !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }
}

enum SIPEngineEvent: Equatable {
    case engineReady
    case registering
    case registered
    case registrationFailed(String)
    case incoming(phone: String, displayName: String)
    case outgoing(phone: String)
    case ringing
    case established
    case closed(reason: String)
    case message(sender: String, body: String)
    case diagnostics(latencyMs: Int, jitterMs: Int, packetLossPercent: Double)
    case audioLevel(transmit: Bool, level: Double)
    case audioSpectrum(transmit: Bool, bands: [Double])
    case stopped(unexpected: Bool, reason: String)

    var diagnosticName: String {
        switch self {
        case .engineReady: "engine_ready"
        case .registering: "registering"
        case .registered: "registered"
        case .registrationFailed: "registration_failed"
        case .incoming: "call_incoming"
        case .outgoing: "call_outgoing"
        case .ringing: "call_ringing"
        case .established: "call_established"
        case .closed: "call_closed"
        case .message: "message"
        case .diagnostics: "call_diagnostics"
        case .audioLevel: "audio_level"
        case .audioSpectrum: "audio_spectrum"
        case .stopped: "engine_stopped"
        }
    }

    /// Причина сбоя для журнала диагностики: без неё по логам не понять,
    /// что именно ответила АТС (403, 503, таймаут, сброс соединения…).
    var diagnosticReason: String? {
        switch self {
        case let .registrationFailed(reason), let .closed(reason), let .stopped(_, reason):
            reason.isEmpty ? nil : reason
        default:
            nil
        }
    }
}

enum SIPCommandResult: Equatable {
    case success
    case failure(String)
    case uncertain(String)

    var errorMessage: String? {
        switch self {
        case .success: nil
        case let .failure(reason), let .uncertain(reason): reason
        }
    }
}

@MainActor
protocol SIPEngine: AnyObject {
    var onEvent: ((SIPEngineEvent) -> Void)? { get set }
    var isRunning: Bool { get }
    func start(configuration: SIPAccountConfiguration)
    func stop() async
    func hardStop()
    func emergencyStop()
    /// Повторная регистрация текущей учётной записи без перезапуска ядра.
    func refreshRegistration()
    func dial(_ phone: String, completion: @escaping (SIPCommandResult) -> Void)
    func answer(completion: @escaping (SIPCommandResult) -> Void)
    func hangup() -> Bool
    func setMuted(_ muted: Bool, completion: @escaping (SIPCommandResult) -> Void)
    func sendDTMF(_ digit: String, completion: @escaping (SIPCommandResult) -> Void)
}
