import Foundation

/// Текст конфигурации baresip и параметры учётной записи для команды uanew.
enum EngineConfigWriter {
    /// Срок регистрации, который фонер просит у АТС (секунды).
    static let registrationInterval = 300

    /// Параметры команды menu «uareg <regint> <index>». Индекс обязателен:
    /// через ctrl_tcp «uareg 300» без индекса baresip молча игнорирует
    /// (menu_ua_carg ждёт два слова), и ни регистрации, ни отмены не будет.
    /// У SIPL одна учётная запись — индекс 0.
    static func uaregParams(interval: Int) -> String { "\(interval) 0" }

    static func accountAOR(_ configuration: SIPAccountConfiguration) -> String {
        let domain = normalizedDomain(configuration)
        let transport: String? = switch configuration.transport {
        case .automatic: "udp"
        case .udp: "udp"
        case .tcp: "tcp"
        case .tls: "tls"
        }
        let transportParameter = transport.map { ";transport=\($0)" } ?? ""
        let dtmf = switch configuration.dtmfMode {
        case .rfc2833: "rtpevent"
        case .sipInfo: "info"
        case .automatic: "auto"
        }
        let authID = configuration.authID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? configuration.username
            : configuration.authID
        // ctrl_tcp передаёт параметр uanew через строковый парсер и повреждает
        // display name в кавычках. Для SIP-регистрации он не нужен.
        var value = "<sip:\(configuration.username)@\(domain)\(transportParameter)>"
        value += ";auth_user=\(quoted(authID));auth_pass=\(quoted(configuration.password))"
        value += ";audio_codecs=PCMA/8000/1,PCMU/8000/1;dtmfmode=\(dtmf);regint=\(registrationInterval);fbregint=20;rwait=5"

        let proxy = normalizedProxy(configuration)
        if !proxy.isEmpty { value += ";outbound=\(quoted("sip:\(proxy)\(transportParameter)"))" }
        let stun = configuration.stunServer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stun.isEmpty { value += ";medianat=stun;stunserver=\(quoted(stun.hasPrefix("stun:") ? stun : "stun:\(stun)"))" }
        return value
    }

    static func normalizedDomain(_ configuration: SIPAccountConfiguration) -> String {
        var domain = configuration.domain.trimmingCharacters(in: .whitespacesAndNewlines)
        if domain.isEmpty { domain = configuration.server.trimmingCharacters(in: .whitespacesAndNewlines) }
        domain = domain.replacingOccurrences(of: "sip:", with: "", options: [.anchored, .caseInsensitive])
        if domain.contains(":") { return domain }
        let port = configuration.port.trimmingCharacters(in: .whitespacesAndNewlines)
        return port.isEmpty ? domain : "\(domain):\(port)"
    }

    private static func normalizedProxy(_ configuration: SIPAccountConfiguration) -> String {
        var proxy = configuration.outboundProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        if proxy.isEmpty { proxy = configuration.server.trimmingCharacters(in: .whitespacesAndNewlines) }
        proxy = proxy.replacingOccurrences(of: "sip:", with: "", options: [.anchored, .caseInsensitive])
        if proxy.contains(":") { return proxy }
        let port = configuration.port.trimmingCharacters(in: .whitespacesAndNewlines)
        return port.isEmpty ? proxy : "\(proxy):\(port)"
    }

    private static func quoted(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    private static func configNumber(_ value: Double) -> String {
        String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// Файл config для каталога ядра. Порт ctrl_tcp слушает только localhost.
    static func configFile(
        configuration: SIPAccountConfiguration,
        modulePath: String,
        audioPath: String,
        controlPort: UInt16
    ) -> String {
        let inputDevice = configuration.inputDevice.isEmpty ? "default" : configuration.inputDevice
        let outputDevice = configuration.outputDevice.isEmpty ? "default" : configuration.outputDevice
        return """
        sip_listen 0.0.0.0:0
        sip_transports udp,tcp,tls
        call_local_timeout 120
        call_max_calls 1
        call_accept no
        audio_player coreaudio,\(quoted(outputDevice))
        audio_source coreaudio,\(quoted(inputDevice))
        sipl_audio_input_gain \(configNumber(configuration.inputGain))
        sipl_audio_output_gain \(configNumber(configuration.outputGain))
        audio_path \(audioPath)
        audio_level yes
        audio_buffer 20-160
        audio_buffer_mode adaptive
        audio_jitter_buffer_type adaptive
        audio_jitter_buffer_ms 40-160
        rtp_stats yes
        rtp_timeout 60
        module_path \(modulePath)
        module g711.so
        module auconv.so
        module auresamp.so
        module sipl_audio_tap.so
        module vumeter.so
        module coreaudio.so
        module uuid.so
        module stun.so
        module turn.so
        module ice.so
        module_app menu.so
        module_app ctrl_tcp.so
        module_app netroam.so
        ctrl_tcp_listen 127.0.0.1:\(controlPort)
        menu_message_tone no
        ring_aufile none
        ringback_aufile ringback.wav
        hangup_aufile none
        """
    }
}
