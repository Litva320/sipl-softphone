import AppKit
import CoreServices
import Foundation

@MainActor
final class TelLinkHandler: ObservableObject {
    static let siplBundleIdentifier = "ru.sipl.mac"

    @Published private(set) var currentHandlerName = "Не определён"
    @Published private(set) var isSIPLDefault = false
    @Published private(set) var lastError: String?

    private let defaults = UserDefaults.standard

    init() { refresh() }

    func makeSIPLDefault() {
        let current = currentBundleIdentifier()
        if let current, current != Self.siplBundleIdentifier {
            defaults.set(current, forKey: "previousTelHandlerBundleID")
        }
        let status = LSSetDefaultHandlerForURLScheme("tel" as CFString, Self.siplBundleIdentifier as CFString)
        lastError = status == noErr ? nil : "Не удалось назначить SIPL: \(status)"
        refresh()
    }

    func restorePreviousHandler() {
        guard let previous = defaults.string(forKey: "previousTelHandlerBundleID"), !previous.isEmpty else {
            lastError = "Предыдущий обработчик неизвестен"
            return
        }
        let status = LSSetDefaultHandlerForURLScheme("tel" as CFString, previous as CFString)
        lastError = status == noErr ? nil : "Не удалось вернуть обработчик: \(status)"
        refresh()
    }

    func refresh() {
        let identifier = currentBundleIdentifier()
        isSIPLDefault = identifier == Self.siplBundleIdentifier
        if isSIPLDefault {
            currentHandlerName = "SIPL"
        } else if let identifier {
            switch identifier {
            case "com.apple.FaceTime", "com.apple.mobilephone":
                currentHandlerName = "FaceTime / iPhone"
            default:
                currentHandlerName = identifier
            }
        } else {
            currentHandlerName = "Не определён"
        }
    }

    private func currentBundleIdentifier() -> String? {
        guard let url = URL(string: "tel:+100"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return Bundle(url: appURL)?.bundleIdentifier
    }
}
