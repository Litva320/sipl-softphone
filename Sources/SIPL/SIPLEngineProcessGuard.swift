import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// Prevents a crashed SIPL instance from leaving its bundled baresip process
/// behind. The next engine start removes only processes with the exact bundled
/// executable path, so unrelated softphones are not touched.
enum SIPLEngineProcessGuard {
    static let pidFileName = "baresip.pid"

    static func pidFileURL(in engineDirectory: URL) -> URL {
        engineDirectory.appendingPathComponent(pidFileName)
    }

    /// Асинхронный вариант: между проверками поток приостанавливается, поэтому
    /// интерфейс приложения не замирает на время ожидания.
    @discardableResult
    static func cleanupStaleProcesses(
        executablePath: String,
        pidFileURL: URL,
        timeout: TimeInterval = 1.5
    ) async -> Bool {
        let victims = staleEnginePIDs(executablePath: executablePath, pidFileURL: pidFileURL)
        for pid in victims {
            _ = Darwin.kill(pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if victims.allSatisfy({ !isProcessAlive($0) }) { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        for pid in victims where isProcessAlive(pid) {
            _ = Darwin.kill(pid, SIGKILL)
        }

        let isClear = victims.allSatisfy { !isProcessAlive($0) }
        if isClear {
            try? FileManager.default.removeItem(at: pidFileURL)
        }
        return isClear
    }

    /// Ищет брошенные движки двумя способами. Первый — точное совпадение пути
    /// исполняемого файла. Второй — PID-файл: он выручает, когда приложение
    /// обновили поверх работающего движка и путь во время его запуска указывал
    /// на другой файл. От убийства чужого процесса защищает проверка имени:
    /// бьём только процессы с именем baresip.
    private static func staleEnginePIDs(executablePath: String, pidFileURL: URL) -> Set<Int32> {
        var pids = Set(processIDs(matching: executablePath))
        if let recorded = readPID(at: pidFileURL),
           recorded > 1,
           recorded != ProcessInfo.processInfo.processIdentifier,
           isProcessAlive(recorded),
           processName(recorded) == "baresip" {
            pids.insert(recorded)
        }
        return pids
    }

    /// Жив ли процесс. kill(pid, 0) не доставляет сигнал, но отвечает на вопрос.
    static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Имя процесса из таблицы ядра; работает даже когда путь к исполняемому
    /// файлу уже недоступен.
    private static func processName(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &buffer, CUnsignedInt(buffer.count)) >= 0 else { return nil }
        let name = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let result = String(decoding: name, as: UTF8.self)
        return result.isEmpty ? nil : result
    }

    static func record(pid: Int32, at pidFileURL: URL) throws {
        try Data("\(pid)\n".utf8).write(to: pidFileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: pidFileURL.path
        )
    }

    static func clearIfOwned(pid: Int32, at pidFileURL: URL) {
        guard readPID(at: pidFileURL) == pid else { return }
        try? FileManager.default.removeItem(at: pidFileURL)
    }

    static func readPID(at pidFileURL: URL) -> Int32? {
        guard let text = try? String(contentsOf: pidFileURL, encoding: .utf8) else { return nil }
        return parsePID(text)
    }

    static func parsePID(_ text: String) -> Int32? {
        guard let value = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 else {
            return nil
        }
        return value
    }

    struct RunningProcess {
        let pid: Int32
        let executablePath: String
    }

    /// Все запущенные процессы с путями их исполняемых файлов.
    static func runningProcesses() -> [RunningProcess] {
        #if canImport(Darwin)
        // ВАЖНО: proc_listallpids(nil, 0) возвращает оценку ЧИСЛА процессов,
        // а не размер буфера в байтах. Если выделить мало слотов, список
        // молча усекается — и часть процессов (например, осиротевший движок)
        // в него не попадает. Поэтому растим буфер, пока он не вместит всё.
        var capacity = max(128, Int(proc_listallpids(nil, 0)) + 32)
        while capacity <= 16_384 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let processCount = pids.withUnsafeMutableBytes { rawBuffer in
                proc_listallpids(rawBuffer.baseAddress, Int32(rawBuffer.count))
            }
            guard processCount > 0 else { return [] }
            if Int(processCount) < capacity {
                return pids.prefix(Int(processCount)).compactMap { pid in
                    guard pid > 0, let path = processPath(for: pid) else { return nil }
                    return RunningProcess(pid: pid, executablePath: path)
                }
            }
            capacity *= 2
        }
        return []
        #else
        return []
        #endif
    }

    /// PID всех процессов с точным путём исполняемого файла.
    static func processIDs(matching executablePath: String) -> [Int32] {
        runningProcesses()
            .filter { $0.executablePath == executablePath }
            .map(\.pid)
    }

    /// PID всех процессов по имени исполняемого файла — независимо от того,
    /// откуда они запущены (установленное приложение или dev-сборка).
    static func processIDs(runningExecutableNamed name: String) -> [Int32] {
        runningProcesses()
            .filter { ($0.executablePath as NSString).lastPathComponent == name }
            .map(\.pid)
    }

    private static func processPath(for pid: pid_t) -> String? {
        #if canImport(Darwin)
        // PROC_PIDPATHINFO_MAXSIZE равен 4 КиБ, и syscall отклоняет больший
        // буфер с ошибкой EOVERFLOW — буфер обязан быть ровно такого размера.
        var buffer = [UInt8](repeating: 0, count: 4_096)
        let length = buffer.withUnsafeMutableBytes { rawBuffer in
            proc_pidpath(pid, rawBuffer.baseAddress, UInt32(rawBuffer.count))
        }
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
        #else
        return nil
        #endif
    }
}
