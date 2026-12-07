import Foundation

/// Протокол модуля baresip ctrl_tcp: кадры netstring («длина:данные,»)
/// с JSON внутри, события ядра и пакеты спектра от sipl_audio_tap.
/// Только чистые функции — их удобно проверять тестами без запуска ядра.
enum CtrlTcpProtocol {
    /// Разумный предел длины кадра: защищает парсер от абсурдных чисел
    /// в битом потоке.
    static let maxFrameLength = 256 * 1024

    enum FrameError: Error { case malformed }

    static func encodeFrame(_ payload: Data) -> Data {
        var frame = Data("\(payload.count):".utf8)
        frame.append(payload)
        frame.append(44)
        return frame
    }

    /// Забирает из буфера все целые кадры; неполный хвост остаётся ждать
    /// продолжения. Битый поток (не число в длине, длина больше предела,
    /// нет запятой в конце кадра) очищает буфер и бросает ошибку — после
    /// этого соединение с ядром нужно переоткрыть.
    static func extractFrames(from buffer: inout Data) throws -> [Data] {
        var frames: [Data] = []
        while !buffer.isEmpty {
            guard let colon = buffer.firstIndex(of: 58) else {
                guard buffer.count <= 6, buffer.allSatisfy({ (48...57).contains($0) }) else {
                    buffer.removeAll(); throw FrameError.malformed
                }
                break
            }
            let prefix = buffer[..<colon]
            guard !prefix.isEmpty, prefix.count <= 6,
                  prefix.allSatisfy({ (48...57).contains($0) }),
                  let text = String(data: prefix, encoding: .utf8),
                  let length = Int(text), length <= maxFrameLength else {
                buffer.removeAll(); throw FrameError.malformed
            }
            let header = prefix.count + 1
            guard buffer.count >= header + length + 1 else { break }
            let begin = buffer.index(buffer.startIndex, offsetBy: header)
            let end = buffer.index(begin, offsetBy: length)
            guard buffer[end] == 44 else { buffer.removeAll(); throw FrameError.malformed }
            frames.append(Data(buffer[begin..<end]))
            buffer.removeSubrange(..<buffer.index(after: end))
        }
        return frames
    }

    static func decodeEventObject(_ object: [String: Any]) -> SIPEngineEvent? {
        if object["message"] as? Bool == true {
            let sender = cleanPeer(object["from"] as? String ?? "АТС")
            let body = object["body"] as? String ?? ""
            return body.isEmpty ? nil : .message(sender: sender, body: body)
        }
        guard object["event"] as? Bool == true, let type = object["type"] as? String else { return nil }
        let peer = cleanPeer(object["peeruri"] as? String ?? object["param"] as? String ?? "")
        let displayName = object["peerdisplayname"] as? String ?? ""
        let parameter = object["param"] as? String ?? ""

        switch type {
        case "REGISTERING": return .registering
        case "REGISTER_OK": return .registered
        case "REGISTER_FAIL": return .registrationFailed(parameter.isEmpty ? "Сервер отклонил регистрацию" : parameter)
        case "CALL_INCOMING": return .incoming(phone: peer, displayName: displayName)
        case "CALL_OUTGOING": return .outgoing(phone: peer)
        case "CALL_RINGING", "CALL_PROGRESS": return .ringing
        case "CALL_ANSWERED", "CALL_ESTABLISHED": return .established
        case "CALL_CLOSED": return .closed(reason: parameter)
        case "CALL_RTCP":
            if let stats = object["rtcp_stats"] as? [String: Any],
               let rx = stats["rx"] as? [String: Any] {
                // baresip reports RTT and jitter in microseconds; the UI model stores milliseconds.
                let rtt = milliseconds(fromMicroseconds: stats["rtt"])
                let jitter = milliseconds(fromMicroseconds: rx["jit"])
                let lost = rx["lost"] as? Int ?? 0
                let sent = rx["sent"] as? Int ?? 0
                let total = max(0, sent) + max(0, lost)
                let loss = total > 0 ? Double(max(0, lost)) / Double(total) * 100 : 0
                return .diagnostics(latencyMs: rtt, jitterMs: jitter, packetLossPercent: loss)
            }
        case "VU_TX_REPORT", "VU_RX_REPORT":
            if let decibels = Double(parameter) {
                let normalized = min(1, max(0, (decibels + 60) / 60))
                return .audioLevel(transmit: type == "VU_TX_REPORT", level: normalized)
            }
        default: break
        }
        return nil
    }

    static func activeCallCount(fromListCallsResponse text: String) -> Int? {
        guard let marker = text.range(of: "Active calls (") else { return nil }
        let suffix = text[marker.upperBound...]
        guard let closing = suffix.firstIndex(of: ")") else { return nil }
        return Int(suffix[..<closing])
    }

    private static func milliseconds(fromMicroseconds rawValue: Any?) -> Int {
        guard let number = rawValue as? NSNumber else { return 0 }
        let microseconds = number.doubleValue
        guard microseconds.isFinite, microseconds > 0 else { return 0 }
        let milliseconds = min((microseconds / 1_000).rounded(), Double(Int.max))
        return Int(milliseconds)
    }

    private static func cleanPeer(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = result.range(of: "sip:", options: .caseInsensitive) {
            result = String(result[start.upperBound...])
        }
        if let at = result.firstIndex(of: "@") { result = String(result[..<at]) }
        if let semicolon = result.firstIndex(of: ";") { result = String(result[..<semicolon]) }
        return result.isEmpty ? value : result
    }

    static func decodeAudioSpectrumPacket(_ data: Data) -> (transmit: Bool, bands: [Double])? {
        guard data.count >= 8,
              data[0] == 0x53, data[1] == 0x50,
              data[2] == 0x4c, data[3] == 0x56,
              data[4] == 1 else { return nil }
        let count = Int(data[6])
        guard count > 0, count <= 64, data.count >= 8 + count * 2 else { return nil }

        var bands = [Double]()
        bands.reserveCapacity(count)
        for index in 0..<count {
            let offset = 8 + index * 2
            let quantized = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            bands.append(min(1, max(0, Double(quantized) / 65535.0)))
        }
        return (data[5] != 0, bands)
    }
}
