import AVFoundation
import Foundation

/// Звук приложения: встроенный (Resources/CallTones) или свой файл из папки
/// «Свои мелодии». id — имя файла без расширения; он же хранится в настройках.
struct SIPLSound: Hashable, Identifiable {
    let id: String
    let title: String
    let url: URL?

    static func == (lhs: SIPLSound, rhs: SIPLSound) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static let none = SIPLSound(id: "none", title: "Без звука", url: nil)
    static let incomingCalm = builtIn("incoming", title: "Мягкий двойной")
    static let answeredCalm = builtIn("answered", title: "Мягкий подъём")
    static let disconnectCalm = builtIn("disconnect", title: "Мягкое завершение")
    static let systemMessage = builtIn("message", title: "Короткий сигнал")

    private static func builtIn(_ name: String, title: String) -> SIPLSound {
        SIPLSound(
            id: name,
            title: title,
            url: Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "CallTones")
        )
    }

    private static let builtIns = [incomingCalm, answeredCalm, disconnectCalm, systemMessage]
    static let customExtensions: Set<String> = ["wav", "aiff", "aif", "caf", "m4a", "mp3"]

    /// Тесты подменяют папку, чтобы не трогать настоящую.
    nonisolated(unsafe) static var customDirectoryOverride: URL?

    /// ~/Library/Application Support/SIPL/Sounds — сюда пользователь кладёт свои мелодии.
    static var customDirectory: URL {
        customDirectoryOverride ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SIPL/Sounds", isDirectory: true)
    }

    /// Свои мелодии по алфавиту. Папку читаем при каждом открытии списка,
    /// поэтому новые файлы появляются без перезапуска.
    static func customSounds() -> [SIPLSound] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: customDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return files
            .filter { customExtensions.contains($0.pathExtension.lowercased()) }
            .map { url in
                let name = url.deletingPathExtension().lastPathComponent
                return SIPLSound(id: name, title: name.replacingOccurrences(of: "_", with: " "), url: url)
            }
            .filter { sound in !builtIns.contains(sound) && sound != .none }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Варианты для списка: встроенный звук, свои мелодии, «Без звука».
    static func options(builtIn: SIPLSound) -> [SIPLSound] {
        [builtIn] + customSounds() + [.none]
    }

    /// Звук по id из настроек; если файл удалили — встроенный звук по умолчанию.
    static func resolve(id: String?, fallback: SIPLSound) -> SIPLSound {
        guard let id, !id.isEmpty else { return fallback }
        if id == none.id { return .none }
        if let builtIn = builtIns.first(where: { $0.id == id }) { return builtIn }
        return customSounds().first(where: { $0.id == id }) ?? fallback
    }
}

@MainActor
final class CallTonePlayer {
    private var player: AVAudioPlayer?
    private var stopTask: Task<Void, Never>?

    func play(_ tone: SIPLSound, volume: Double, repeats: Bool = false, maximumDuration: TimeInterval? = nil) {
        stop()
        guard let url = tone.url else { return }

        player = try? AVAudioPlayer(contentsOf: url)
        player?.numberOfLoops = repeats ? -1 : 0
        player?.volume = Float(min(1, max(0, volume)))
        player?.play()

        if let maximumDuration {
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(maximumDuration))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
    }
}
