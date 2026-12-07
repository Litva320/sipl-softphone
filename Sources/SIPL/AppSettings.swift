import Foundation
import Security
import ServiceManagement
import SwiftUI

enum SIPTransport: String, CaseIterable, Identifiable {
    case automatic = "Автоматически"
    case udp = "UDP"
    case tcp = "TCP"
    case tls = "TLS"

    var id: String { rawValue }
}

enum DTMFMode: String, CaseIterable, Identifiable {
    case rfc2833 = "RTP (RFC 2833)"
    case sipInfo = "SIP INFO"
    case automatic = "Автоматически"

    var id: String { rawValue }
}

@MainActor
final class AppSettings: ObservableObject {
    private let defaults: UserDefaults
    private let passwordWriter: (String) throws -> Void
    private let passwordReader: () throws -> String?
    @Published private(set) var passwordPersistenceError: String?
    private var passwordEdited = false
    private var restoringPassword = false

    @Published var autoAnswerEnabled: Bool { didSet { save() } }
    @Published var autoAnswerDelay: Double { didSet { save() } }
    @Published var outgoingTimeout: Double { didSet { save() } }
    @Published var theme: SIPLTheme { didSet { save() } }
    @Published var selectedInputDevice: String { didSet { save() } }
    @Published var selectedOutputDevice: String { didSet { save() } }

    @Published var sipServer: String { didSet { save() } }
    @Published var sipDomain: String { didSet { save() } }
    @Published var sipPort: String { didSet { save() } }
    @Published var sipUsername: String { didSet { save() } }
    @Published var sipAuthID: String { didSet { save() } }
    @Published var sipDisplayName: String { didSet { save() } }
    @Published var outboundProxy: String { didSet { save() } }
    @Published var transport: SIPTransport { didSet { save() } }
    @Published var stunServer: String { didSet { save() } }
    @Published var dtmfMode: DTMFMode { didSet { save() } }
    /// Префикс, который добавляется к номерам без кода страны («+38»).
    @Published var dialPrefix: String {
        didSet {
            PhoneNumbering.dialPrefix = dialPrefix
            save()
        }
    }
    @Published var launchAtLogin: Bool { didSet { save(); LaunchAtLoginManager.setEnabled(launchAtLogin) } }
    @Published var incomingNotificationsEnabled: Bool { didSet { save() } }
    @Published var callbackNotificationsEnabled: Bool { didSet { save() } }
    @Published var systemMessageNotificationsEnabled: Bool { didSet { save() } }
    @Published var notificationSoundsEnabled: Bool { didSet { save() } }
    @Published var systemMessageSoundEnabled: Bool { didSet { save() } }
    @Published var incomingCallTone: SIPLSound { didSet { save() } }
    @Published var answeredCallTone: SIPLSound { didSet { save() } }
    @Published var disconnectCallTone: SIPLSound { didSet { save() } }
    @Published var systemMessageTone: SIPLSound { didSet { save() } }
    @Published var callSoundVolume: Double { didSet { save() } }
    @Published var inputVolume: Double { didSet { save() } }
    @Published var outputVolume: Double { didSet { save() } }
    @Published var outputVolumeGuardEnabled: Bool { didSet { save() } }
    @Published var lineShouldConnect: Bool { didSet { save() } }
    @Published var quickDials: [QuickDialEntry] { didSet { save() } }
    @Published var quickDialSort: QuickDialSort { didSet { save() } }
    @Published var showAdvancedSIP: Bool = false

    var effectiveToneVolume: Double {
        min(max(callSoundVolume * outputVolume, 0), 1)
    }

    @Published var sipPassword: String {
        didSet {
            guard !restoringPassword else { return }
            passwordEdited = true
            persistPassword()
        }
    }

    init(defaults: UserDefaults = .standard,
         passwordReader: @escaping () throws -> String? = { try KeychainStore.read(service: "ru.sipl.mac", account: "sip-password") },
         passwordWriter: @escaping (String) throws -> Void = { try KeychainStore.save($0, service: "ru.sipl.mac", account: "sip-password") },
         applyLoginSetting: Bool = true) {
        self.defaults = defaults
        self.passwordWriter = passwordWriter
        self.passwordReader = passwordReader
        autoAnswerEnabled = defaults.bool(forKey: "autoAnswerEnabled")
        autoAnswerDelay = defaults.object(forKey: "autoAnswerDelay") as? Double ?? 1
        outgoingTimeout = defaults.object(forKey: "outgoingTimeout") as? Double ?? 35
        theme = SIPLTheme(rawValue: defaults.string(forKey: "theme") ?? "") ?? .system
        selectedInputDevice = defaults.string(forKey: "selectedInputDevice") ?? "system"
        selectedOutputDevice = defaults.string(forKey: "selectedOutputDevice") ?? "system"
        sipServer = defaults.string(forKey: "sipServer") ?? ""
        sipDomain = defaults.string(forKey: "sipDomain") ?? ""
        sipPort = defaults.string(forKey: "sipPort") ?? "5060"
        sipUsername = defaults.string(forKey: "sipUsername") ?? ""
        sipAuthID = defaults.string(forKey: "sipAuthID") ?? ""
        sipDisplayName = defaults.string(forKey: "sipDisplayName") ?? ""
        outboundProxy = defaults.string(forKey: "outboundProxy") ?? ""
        transport = SIPTransport(rawValue: defaults.string(forKey: "transport") ?? "") ?? .automatic
        stunServer = defaults.string(forKey: "stunServer") ?? ""
        dtmfMode = DTMFMode(rawValue: defaults.string(forKey: "dtmfMode") ?? "") ?? .rfc2833
        // До появления настройки номера всегда приводились к +380…: существующей
        // установке оставляем это поведение, новой — набор без префикса.
        let prefix = defaults.string(forKey: "dialPrefix")
            ?? (defaults.object(forKey: "sipServer") != nil ? "+38" : "")
        dialPrefix = prefix
        PhoneNumbering.dialPrefix = prefix
        launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        incomingNotificationsEnabled = defaults.object(forKey: "incomingNotificationsEnabled") as? Bool ?? true
        callbackNotificationsEnabled = defaults.object(forKey: "callbackNotificationsEnabled") as? Bool ?? true
        systemMessageNotificationsEnabled = defaults.object(forKey: "systemMessageNotificationsEnabled") as? Bool ?? true
        notificationSoundsEnabled = defaults.object(forKey: "notificationSoundsEnabled") as? Bool ?? true
        systemMessageSoundEnabled = defaults.object(forKey: "systemMessageSoundEnabled") as? Bool ?? true
        incomingCallTone = SIPLSound.resolve(id: defaults.string(forKey: "incomingCallTone"), fallback: .incomingCalm)
        answeredCallTone = SIPLSound.resolve(id: defaults.string(forKey: "answeredCallTone"), fallback: .answeredCalm)
        disconnectCallTone = SIPLSound.resolve(id: defaults.string(forKey: "disconnectCallTone"), fallback: .disconnectCalm)
        systemMessageTone = SIPLSound.resolve(id: defaults.string(forKey: "systemMessageTone"), fallback: .systemMessage)
        callSoundVolume = defaults.object(forKey: "callSoundVolume") as? Double ?? 0.55
        inputVolume = defaults.object(forKey: "inputVolume") as? Double ?? 1.0
        outputVolume = defaults.object(forKey: "outputVolume") as? Double ?? 0.55
        outputVolumeGuardEnabled = defaults.object(forKey: "outputVolumeGuardEnabled") as? Bool ?? true
        lineShouldConnect = defaults.object(forKey: "lineShouldConnect") as? Bool ?? true
        if let data = defaults.data(forKey: "quickDials"),
           let decoded = try? JSONDecoder().decode([QuickDialEntry].self, from: data) {
            quickDials = decoded
        } else {
            quickDials = []
        }
        quickDialSort = QuickDialSort(rawValue: defaults.string(forKey: "quickDialSort") ?? "") ?? .pinnedFirst
        do { sipPassword = try passwordReader() ?? "" }
        catch {
            sipPassword = ""
            passwordPersistenceError = "Не удалось прочитать пароль из Связки ключей. Повторите попытку."
        }
        if applyLoginSetting { LaunchAtLoginManager.setEnabled(launchAtLogin) }
    }

    private func persistPassword() {
        do {
            try passwordWriter(sipPassword)
            passwordPersistenceError = nil
        } catch {
            passwordPersistenceError = "Пароль не сохранён. Не закрывайте SIPL; повторите сохранение."
        }
    }

    func retryPasswordPersistence() {
        guard passwordPersistenceError != nil else { return }
        if passwordEdited { persistPassword(); return }
        do {
            // Reading must never overwrite an inaccessible keychain entry with an empty value.
            let recovered = try passwordReader() ?? ""
            restoringPassword = true
            sipPassword = recovered
            restoringPassword = false
            passwordPersistenceError = nil
        } catch {
            passwordPersistenceError = "Не удалось прочитать пароль из Связки ключей. Повторите попытку."
        }
    }

    private func save() {
        defaults.set(autoAnswerEnabled, forKey: "autoAnswerEnabled")
        defaults.set(autoAnswerDelay, forKey: "autoAnswerDelay")
        defaults.set(outgoingTimeout, forKey: "outgoingTimeout")
        defaults.set(theme.rawValue, forKey: "theme")
        defaults.set(selectedInputDevice, forKey: "selectedInputDevice")
        defaults.set(selectedOutputDevice, forKey: "selectedOutputDevice")
        defaults.set(sipServer, forKey: "sipServer")
        defaults.set(dialPrefix, forKey: "dialPrefix")
        defaults.set(sipDomain, forKey: "sipDomain")
        defaults.set(sipPort, forKey: "sipPort")
        defaults.set(sipUsername, forKey: "sipUsername")
        defaults.set(sipAuthID, forKey: "sipAuthID")
        defaults.set(sipDisplayName, forKey: "sipDisplayName")
        defaults.set(outboundProxy, forKey: "outboundProxy")
        defaults.set(transport.rawValue, forKey: "transport")
        defaults.set(stunServer, forKey: "stunServer")
        defaults.set(dtmfMode.rawValue, forKey: "dtmfMode")
        defaults.set(launchAtLogin, forKey: "launchAtLogin")
        defaults.set(incomingNotificationsEnabled, forKey: "incomingNotificationsEnabled")
        defaults.set(callbackNotificationsEnabled, forKey: "callbackNotificationsEnabled")
        defaults.set(systemMessageNotificationsEnabled, forKey: "systemMessageNotificationsEnabled")
        defaults.set(notificationSoundsEnabled, forKey: "notificationSoundsEnabled")
        defaults.set(systemMessageSoundEnabled, forKey: "systemMessageSoundEnabled")
        defaults.set(incomingCallTone.id, forKey: "incomingCallTone")
        defaults.set(answeredCallTone.id, forKey: "answeredCallTone")
        defaults.set(disconnectCallTone.id, forKey: "disconnectCallTone")
        defaults.set(systemMessageTone.id, forKey: "systemMessageTone")
        defaults.set(callSoundVolume, forKey: "callSoundVolume")
        defaults.set(inputVolume, forKey: "inputVolume")
        defaults.set(outputVolume, forKey: "outputVolume")
        defaults.set(outputVolumeGuardEnabled, forKey: "outputVolumeGuardEnabled")
        defaults.set(lineShouldConnect, forKey: "lineShouldConnect")
        if let data = try? JSONEncoder().encode(quickDials) {
            defaults.set(data, forKey: "quickDials")
        }
        defaults.set(quickDialSort.rawValue, forKey: "quickDialSort")
    }
}

@MainActor
enum LaunchAtLoginManager {
    static func setEnabled(_ enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let service = SMAppService.mainApp
        if enabled, service.status != .enabled {
            try? service.register()
        } else if !enabled, service.status == .enabled {
            try? service.unregister()
        }
    }
}

enum KeychainStore {
    struct Failure: Error { let status: OSStatus }
    static func save(_ value: String, service: String, account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insertion = query
            insertion[kSecValueData as String] = data
            let insertionStatus = SecItemAdd(insertion as CFDictionary, nil)
            guard insertionStatus == errSecSuccess else { throw Failure(status: insertionStatus) }
        } else if status != errSecSuccess {
            throw Failure(status: status)
        }
    }

    static func read(service: String, account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw Failure(status: errSecDecode)
        }
        return value
    }
}
