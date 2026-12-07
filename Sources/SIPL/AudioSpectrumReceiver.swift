import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Owns the UDP/DispatchSource side of the PCM spectrum bridge. It is kept
/// outside SIPCoreService's MainActor so DispatchSource callbacks never
/// inherit the main actor and cannot trigger Swift's isolation assertion.
final class AudioSpectrumReceiver: @unchecked Sendable {
    private let socketFD: Int32
    private let source: DispatchSourceRead
    private let onPacket: @Sendable (Data) -> Void

    init?(port: UInt16, onPacket: @escaping @Sendable (Data) -> Void) {
        let socketFD = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard socketFD >= 0 else { return nil }

        var reuseAddress: Int32 = 1
        _ = withUnsafePointer(to: &reuseAddress) {
            setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, $0, socklen_t(MemoryLayout<Int32>.size))
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(socketFD)
            return nil
        }

        let currentFlags = fcntl(socketFD, F_GETFL, 0)
        if currentFlags >= 0 {
            _ = fcntl(socketFD, F_SETFL, currentFlags | O_NONBLOCK)
        }

        self.socketFD = socketFD
        self.source = DispatchSource.makeReadSource(
            fileDescriptor: socketFD,
            queue: DispatchQueue(label: "com.sipl.audio-spectrum", qos: .userInitiated)
        )
        self.onPacket = onPacket

        self.source.setCancelHandler { Darwin.close(socketFD) }
        self.source.setEventHandler { [weak self] in
            guard let self else { return }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = recv(socketFD, &buffer, buffer.count, 0)
                guard count > 0 else { break }
                self.onPacket(Data(buffer.prefix(count)))
            }
        }
    }

    func start() {
        source.resume()
    }

    func cancel() {
        source.cancel()
    }
}
