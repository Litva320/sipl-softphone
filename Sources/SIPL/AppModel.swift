import AppKit
import AVFoundation
import Foundation
import Network
import SwiftUI

struct PendingOutgoingCall: Equatable {
    let phone: String
    let suggestedName: String
    var reminderID: UUID? = nil
}

@MainActor
final class AppModel: ObservableObject {
    @Published var section: AppSection = .calls
    @Published var contacts: [Contact] = []
    @Published var calls: [CallRecord] = []
    @Published var selectedContactID: UUID?
    @Published var selectedCallID: UUID?
    @Published var selectedNoteVisible = false
    @Published var selectedContactDetailVisible = false
    @Published var searchText = ""
    @Published var historyFilter: HistoryFilter = .all
    @Published var reminders: [CallbackReminder] = []
    @Published var systemMessages: [SystemMessage] = []
    @Published var systemMessagesPresented = false
    @Published private(set) var lineStatus: SIPLineStatus
    @Published private(set) var lineStatusDetail = ""
    @Published private(set) var microphoneAccessDenied = false
    @Published private(set) var pendingDial: PendingOutgoingCall?

    let settings: AppSettings
    let audioDevices = AudioDeviceManager()
    let notifications = NotificationManager()
    let telLinkHandler = TelLinkHandler()
    let sipEngine: any SIPEngine
    let call: CallCoordinator
    private let systemMessageTonePlayer = CallTonePlayer()
    private let connectionLossTonePlayer = CallTonePlayer()
    private let soundPreviewPlayer = CallTonePlayer()
    private let database: DatabaseService
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "ru.sipl.mac.network-status")
    private var networkAvailable = true
    private var reconnectTask: Task<Void, Never>?
    private var callRecoveryTask: Task<Void, Never>?
    @Published var operationError: String?
    @Published private(set) var storageError: String?
    @Published private(set) var settingsApplyPending = false
    private var connectionGeneration = UUID()
    private let systemIntegrationEnabled: Bool
    private var shuttingDown = false
    private var reconnectAttempt = 0
    /// Одиночный отказ при обновлении регистрации: сначала просим ядро
    /// перерегистрироваться и только потом, если не помогло, перезапускаем его.
    private var registrationGraceTask: Task<Void, Never>?
    /// Ползунок громкости шлёт десятки значений подряд; ядро перезапускаем
    /// один раз, когда пользователь отпустил ползунок.
    private var volumeApplyTask: Task<Void, Never>?
    var volumeApplyDelay: Duration = .milliseconds(600)
    var registrationRetryDelay: Duration = .seconds(3)
    var registrationGracePeriod: Duration = .seconds(20)

    init(settings: AppSettings, database: DatabaseService = DatabaseService(),
         sipEngine: any SIPEngine = SIPCoreService(), startServices: Bool = true) {
        self.settings = settings
        self.systemIntegrationEnabled = startServices
        self.lineStatus = settings.lineShouldConnect ? .connecting : .offline
        self.database = database
        self.sipEngine = sipEngine
        self.call = CallCoordinator(database: database, settings: settings, sipEngine: sipEngine)
        self.call.onPhaseChanged = { [weak self] in
            self?.objectWillChange.send()
            self?.syncOutputVolumeGuard()
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.resumeDeferredWork()
            }
        }
        self.call.onActionError = { [weak self] in self?.operationError = $0 }
        self.database.onWriteStateChanged = { [weak self] in self?.storageError = $0 }
        self.storageError = database.writeError
        self.call.onInteractionChanged = { [weak self] in self?.objectWillChange.send() }
        self.call.onHistoryChanged = { [weak self] record in self?.applyFinishedCall(record) }
        self.call.onIncomingCall = { [weak self] contact in self?.handleIncomingCall(contact) }
        self.call.onIncomingCallAnswered = { [weak self] in self?.sendToBackground() }
        self.call.onCallAnsweredOrEnded = { [weak self] in self?.notifications.clearIncoming() }
        self.call.onCallStateRecoveryNeeded = { [weak self] in self?.recoverStuckCallState() }
        self.notifications.onAction = { [weak self] event in self?.handleNotificationAction(event) }
        self.sipEngine.onEvent = { [weak self] event in self?.handleSIPEngineEvent(event) }
        if startServices && (settings.incomingNotificationsEnabled || settings.callbackNotificationsEnabled || settings.systemMessageNotificationsEnabled) {
            notifications.requestAuthorization()
        }
        reload()
        guard startServices else { return }
        startNetworkMonitoring()
        if sipConfiguration.isComplete { requestMicrophoneAccess() }
        if settings.lineShouldConnect { reconnectLine(isRecovery: false) }
    }

    deinit {
        pathMonitor.cancel()
        reconnectTask?.cancel()
        callRecoveryTask?.cancel()
        registrationGraceTask?.cancel()
        volumeApplyTask?.cancel()
    }

    // MARK: - Данные: абоненты, история, сообщения

    var selectedContact: Contact? {
        contacts.first { $0.id == selectedContactID }
    }

    var unreadSystemMessageCount: Int {
        systemMessages.filter { !$0.isRead }.count
    }

    private var sipConfiguration: SIPAccountConfiguration {
        SIPAccountConfiguration(
            server: settings.sipServer,
            domain: settings.sipDomain,
            port: settings.sipPort,
            username: settings.sipUsername,
            authID: settings.sipAuthID,
            displayName: settings.sipDisplayName,
            password: settings.sipPassword,
            outboundProxy: settings.outboundProxy,
            transport: settings.transport,
            dtmfMode: settings.dtmfMode,
            stunServer: settings.stunServer,
            inputDevice: selectedAudioDeviceName(settings.selectedInputDevice, devices: audioDevices.inputDevices),
            outputDevice: selectedAudioDeviceName(settings.selectedOutputDevice, devices: audioDevices.outputDevices),
            inputGain: boundedAudioGain(settings.inputVolume),
            outputGain: boundedAudioGain(settings.outputVolume)
        )
    }

    var filteredCalls: [CallRecord] {
        calls.filter { call in
            let filterMatches: Bool = switch historyFilter {
            case .all: true
            case .missed: call.result == .missed || call.result == .noAnswer
            case .incoming: call.direction == .incoming
            case .outgoing: call.direction == .outgoing
            }
            guard filterMatches else { return false }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            let note = contacts.first(where: { $0.id == call.contactID })?.note ?? ""
            return [call.displayName, call.phone, normalizePhone(call.phone), note]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    func reload() {
        contacts = database.fetchContacts()
        calls = database.fetchCalls()
        reminders = database.fetchReminders()
        systemMessages = database.fetchSystemMessages()
    }

    /// Обновляет списки точечно, не перечитывая все таблицы: завершённый
    /// звонок просто добавляется в начало уже загруженной истории.
    private func applyFinishedCall(_ record: CallRecord) {
        if let index = calls.firstIndex(where: { $0.id == record.id }) {
            calls[index] = record
        } else {
            calls.insert(record, at: 0)
        }
    }

    private func upsertContactIntoMemory(_ contact: Contact) {
        if let index = contacts.firstIndex(where: { $0.id == contact.id }) {
            contacts[index] = contact
        } else {
            contacts.insert(contact, at: 0)
        }
    }

    private func refreshReminders() {
        reminders = database.fetchReminders()
    }

    func select(_ call: CallRecord) {
        selectedContactID = call.contactID ?? contacts.first {
            $0.normalizedPhone == normalizePhone(call.phone)
        }?.id
        selectedCallID = call.id
        selectedNoteVisible = false
        selectedContactDetailVisible = true
    }

    func openNote(for call: CallRecord) {
        select(call)
        selectedNoteVisible = true
        selectedContactDetailVisible = true
        section = .history
    }

    func closeSelectedContactDetail() {
        withAnimation(.easeOut(duration: 0.16)) {
            selectedContactID = nil
            selectedCallID = nil
            selectedNoteVisible = false
            selectedContactDetailVisible = false
        }
    }

    func receiveSystemMessage(sender: String, body: String, showMacNotification: Bool = true) {
        let message = SystemMessage(
            id: UUID(),
            sender: sender.isEmpty ? "АТС" : sender,
            body: body,
            receivedAt: Date(),
            isRead: false
        )
        database.save(message)
        systemMessages.insert(message, at: 0)
        if settings.systemMessageSoundEnabled {
            systemMessageTonePlayer.play(
                settings.systemMessageTone,
                volume: settings.effectiveToneVolume
            )
        }
        if showMacNotification {
            if !notifications.authorizationGranted { notifications.requestAuthorization() }
            notifications.showSystemMessage(sender: message.sender, body: message.body)
        }
    }

    func openSystemMessages() {
        section = .calls
        systemMessagesPresented = true
        guard let newestMessageDate = systemMessages.first?.receivedAt,
              unreadSystemMessageCount > 0 else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.systemMessages = self.systemMessages.map { message in
                var updated = message
                if message.receivedAt <= newestMessageDate { updated.isRead = true }
                return updated
            }
            self.database.markSystemMessagesRead(through: newestMessageDate)
        }
    }

    func toggleSystemMessages() {
        if systemMessagesPresented { closeSystemMessages() }
        else { openSystemMessages() }
    }

    func closeSystemMessages() {
        systemMessagesPresented = false
    }

    // MARK: - Линия и сеть

    func setLineAvailability(_ shouldConnect: Bool) async {
        connectionGeneration = UUID()
        let generation = connectionGeneration
        callRecoveryTask?.cancel()
        callRecoveryTask = nil
        settings.lineShouldConnect = shouldConnect
        reconnectTask?.cancel()
        cancelRegistrationGrace()
        guard shouldConnect else {
            pendingDial = nil
            lineStatus = .offline
            call.handleEngineUnavailable(reason: "Линия отключена")
            await sipEngine.stop()
            guard connectionGeneration == generation, !settings.lineShouldConnect else { return }
            lineStatus = .offline
            lineStatusDetail = ""
            return
        }
        reconnectLine(isRecovery: false)
    }

    private func startNetworkMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                await self?.handleNetworkPathChange(isAvailable: path.status == .satisfied)
            }
        }
        pathMonitor.start(queue: pathMonitorQueue)
    }

    func handleNetworkPathChange(isAvailable: Bool) async {
        guard !shuttingDown else { return }
        networkAvailable = isAvailable
        guard settings.lineShouldConnect else {
            lineStatus = .offline
            return
        }
        guard isAvailable else {
            connectionGeneration = UUID()
            callRecoveryTask?.cancel()
            callRecoveryTask = nil
            reconnectTask?.cancel()
            cancelRegistrationGrace()
            // Сети нет — прощаться не с кем, останавливаем ядро сразу.
            sipEngine.hardStop()
            call.handleEngineUnavailable(reason: "Нет подключения к сети")
            playConnectionLossToneIfNeeded()
            lineStatus = .reconnecting
            lineStatusDetail = "Нет подключения к интернету"
            return
        }
        if lineStatus != .online {
            reconnectLine(isRecovery: lineStatus == .reconnecting)
        }
    }

    private func reconnectLine(isRecovery: Bool) {
        reconnectTask?.cancel()
        guard settings.lineShouldConnect, !shuttingDown else {
            lineStatus = .offline
            return
        }
        guard networkAvailable else {
            lineStatus = .reconnecting
            return
        }
        let configuration = sipConfiguration
        guard configuration.isComplete else {
            sipEngine.hardStop()
            lineStatus = .notConfigured
            lineStatusDetail = "Заполните сервер, логин и пароль"
            return
        }
        connectionGeneration = UUID()
        cancelRegistrationGrace()
        callRecoveryTask?.cancel()
        callRecoveryTask = nil
        lineStatus = isRecovery ? .reconnecting : .connecting
        lineStatusDetail = isRecovery ? "Повторная регистрация" : "Регистрация на сервере"
        sipEngine.start(configuration: configuration)
    }

    // MARK: - Настройки SIP и звука

    func applySIPSettings() {
        guard case .idle = call.phase else {
            settingsApplyPending = true
            return
        }
        settingsApplyPending = false
        reconnectAttempt = 0
        requestMicrophoneAccess()
        if settings.lineShouldConnect { reconnectLine(isRecovery: false) }
    }

    func applyAudioSettings() {
        guard case .idle = call.phase else {
            settingsApplyPending = true
            return
        }
        settingsApplyPending = false
        audioDevices.applyOutputVolume(settings.outputVolume, selection: settings.selectedOutputDevice)
        if !settings.outputVolumeGuardEnabled {
            audioDevices.stopOutputVolumeGuard()
        } else if case .idle = call.phase {
            // No active call means there is nothing to hold.
        } else {
            audioDevices.beginOutputVolumeGuard(
                value: settings.outputVolume,
                selection: settings.selectedOutputDevice
            )
        }
        guard settings.lineShouldConnect, sipConfiguration.isComplete else { return }
        reconnectLine(isRecovery: true)
    }

    func applyAudioVolumeSettings() {
        audioDevices.applyOutputVolume(settings.outputVolume, selection: settings.selectedOutputDevice)
        volumeApplyTask?.cancel()
        volumeApplyTask = nil
        if case .idle = call.phase {
            let delay = volumeApplyDelay
            volumeApplyTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                self.volumeApplyTask = nil
                self.applyAudioSettings()
            }
        } else if settings.outputVolumeGuardEnabled {
            settingsApplyPending = true
            audioDevices.beginOutputVolumeGuard(
                value: settings.outputVolume,
                selection: settings.selectedOutputDevice
            )
        } else {
            settingsApplyPending = true
            audioDevices.stopOutputVolumeGuard()
        }
    }

    func applyOutputVolumeGuardSettings() {
        guard settings.outputVolumeGuardEnabled else {
            audioDevices.stopOutputVolumeGuard()
            return
        }
        guard case .idle = call.phase else {
            audioDevices.beginOutputVolumeGuard(
                value: settings.outputVolume,
                selection: settings.selectedOutputDevice
            )
            return
        }
    }

    func openCustomSoundsFolder() {
        let directory = SIPLSound.customDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    func previewSound(_ sound: SIPLSound) {
        soundPreviewPlayer.play(sound, volume: settings.effectiveToneVolume, maximumDuration: 5)
    }

    // MARK: - Звонки и быстрый набор

    func callNumber(_ rawPhone: String, suggestedName: String = "") {
        guard !shuttingDown, case .idle = call.phase else { return }
        guard let phone = dialablePhone(rawPhone) else {
            operationError = "Не удалось распознать номер: \(rawPhone)"
            return
        }
        call.dialText = phone
        guard lineStatus.acceptsCalls else {
            if settings.lineShouldConnect {
                pendingDial = PendingOutgoingCall(phone: phone, suggestedName: suggestedName)
                section = .calls
                reconnectLine(isRecovery: true)
            }
            return
        }
        pendingDial = nil
        var contact = database.contact(for: phone, suggestedName: suggestedName)
        upsertContactIntoMemory(contact)
        // В звонке и истории — номер этого вызова, без метки линии прошлых входящих.
        contact.phone = phone
        selectedContactID = contact.id
        section = .calls
        call.startOutgoing(to: contact)
    }

    func callSelectedContact() {
        guard let selectedContact else { return }
        section = .calls
        callNumber(selectedContact.phone, suggestedName: selectedContact.displayName)
    }

    func addQuickDial(phone: String, name: String = "") {
        guard let normalized = dialablePhone(phone) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = settings.quickDials.firstIndex(where: { $0.normalizedPhone == normalized }) {
            var entry = settings.quickDials[index]
            if !trimmedName.isEmpty { entry.name = trimmedName }
            settings.quickDials[index] = entry
        } else {
            settings.quickDials.append(QuickDialEntry(
                id: UUID(),
                phone: normalized,
                name: trimmedName,
                isPinned: false,
                createdAt: Date(),
                lastUsedAt: nil
            ))
        }
    }

    func removeQuickDial(_ entry: QuickDialEntry) {
        settings.quickDials.removeAll { $0.id == entry.id }
    }

    func toggleQuickDialPinned(_ entry: QuickDialEntry) {
        guard let index = settings.quickDials.firstIndex(where: { $0.id == entry.id }) else { return }
        settings.quickDials[index].isPinned.toggle()
    }

    func markQuickDialUsed(_ entry: QuickDialEntry) {
        guard let index = settings.quickDials.firstIndex(where: { $0.id == entry.id }) else { return }
        settings.quickDials[index].lastUsedAt = Date()
    }

    func cancelPendingDial() {
        pendingDial = nil
    }

    func endCurrentCall() {
        call.cancelOrHangup()
    }

    func handleGlobalCallAction() {
        if case .incoming = call.phase {
            call.acceptIncoming()
        } else {
            endCurrentCall()
        }
    }

    func sendToBackground() {
        guard systemIntegrationEnabled else { return }
        NSApplication.shared.hide(nil)
    }

    // MARK: - Абоненты и напоминания

    func updateSelectedContact(name: String? = nil, note: String? = nil) {
        guard var contact = selectedContact else { return }
        if let name { contact.name = name }
        if let note { contact.note = note }
        contact.updatedAt = Date()
        database.save(contact)
        upsertContactIntoMemory(contact)
        selectedContactID = contact.id
    }

    func reminder(for contactID: UUID?) -> CallbackReminder? {
        guard let contactID else { return nil }
        return reminders.first { $0.contactID == contactID }
    }

    func scheduleReminder(for contact: Contact, at fireAt: Date) {
        if let existing = reminder(for: contact.id) {
            notifications.cancelReminder(id: existing.id)
            database.completeReminder(id: existing.id)
        }
        let reminder = CallbackReminder(id: UUID(), contactID: contact.id, phone: contact.phone, fireAt: fireAt, createdAt: Date())
        database.save(reminder)
        if settings.callbackNotificationsEnabled {
            if !notifications.authorizationGranted { notifications.requestAuthorization() }
            notifications.scheduleCallback(reminder, contact: contact, playsSound: settings.notificationSoundsEnabled)
        }
        refreshReminders()
    }

    func cancelReminder(_ reminder: CallbackReminder) {
        notifications.cancelReminder(id: reminder.id)
        database.completeReminder(id: reminder.id)
        refreshReminders()
    }

    // MARK: - Уведомления, tel:-ссылки, окно

    func applyNotificationPreferences() {
        if settings.incomingNotificationsEnabled || settings.callbackNotificationsEnabled || settings.systemMessageNotificationsEnabled {
            notifications.requestAuthorization()
        }

        if !settings.incomingNotificationsEnabled {
            notifications.clearIncoming()
        }

        reminders.forEach { notifications.cancelReminder(id: $0.id) }
        guard settings.callbackNotificationsEnabled else { return }
        for reminder in reminders where reminder.fireAt > Date() {
            guard let contact = contacts.first(where: { $0.id == reminder.contactID }) else { continue }
            notifications.scheduleCallback(reminder, contact: contact, playsSound: settings.notificationSoundsEnabled)
        }
    }

    func handleURL(_ url: URL) {
        let phone: String?
        switch url.scheme?.lowercased() {
        case "tel":
            phone = String(url.absoluteString.dropFirst(4)).removingPercentEncoding
        case "sipl":
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            phone = components?.queryItems?.first(where: { $0.name == "number" })?.value
        default:
            phone = nil
        }
        guard let phone, dialablePhone(phone) != nil else { return }
        activateMainWindow()
        guard case .idle = call.phase else { return }
        callNumber(phone)
    }

    func activateMainWindow() {
        guard systemIntegrationEnabled else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        NSApplication.shared.windows.first(where: { $0.canBecomeKey })?.makeKeyAndOrderFront(nil)
    }

    func handleNotificationAction(_ event: NotificationActionEvent) {
        activateMainWindow()
        switch event {
        case let .callBack(phone, reminderID):
            section = .calls
            pendingDial = PendingOutgoingCall(phone: phone, suggestedName: "", reminderID: reminderID)
            resumeDeferredWork()
        case let .completeReminder(id):
            database.completeReminder(id: id)
            notifications.cancelReminder(id: id)
            refreshReminders()
        case .openSystemMessages:
            openSystemMessages()
        case .openApp:
            break
        }
    }

    // MARK: - События SIP-ядра и переподключение

    func handleSIPEngineEvent(_ event: SIPEngineEvent) {
        guard !shuttingDown else { return }
        if !settings.lineShouldConnect {
            switch event {
            case .closed: break
            default: return
            }
        }
        let recordsLifecycle: Bool = switch event {
        case .audioLevel, .audioSpectrum, .diagnostics: false
        default: true
        }
        if recordsLifecycle {
            var details = [
                "event": event.diagnosticName,
                "line": lineStatus.diagnosticName,
                "call": call.phase.diagnosticName
            ]
            if let reason = event.diagnosticReason { details["reason"] = reason }
            SIPDiagnosticMonitor.shared.record("app.engine_event.received", details: details)
        }
        defer {
            if recordsLifecycle {
                SIPDiagnosticMonitor.shared.record(
                    "app.engine_event.applied",
                    details: [
                        "event": event.diagnosticName,
                        "line": lineStatus.diagnosticName,
                        "call": call.phase.diagnosticName
                    ]
                )
            }
        }
        switch event {
        case .engineReady, .registering:
            // Повторная регистрация в льготный период идёт на живом ядре:
            // линия остаётся online, чтобы входящие не терялись.
            guard registrationGraceTask == nil else { return }
            lineStatus = reconnectAttempt > 0 ? .reconnecting : .connecting
            lineStatusDetail = "Регистрация на SIP-сервере"
        case .registered:
            if registrationGraceTask != nil {
                cancelRegistrationGrace()
                SIPDiagnosticMonitor.shared.record("app.registration.recovered")
            }
            reconnectTask?.cancel()
            reconnectAttempt = 0
            lineStatus = .online
            lineStatusDetail = "Регистрация подтверждена сервером"
            resumeDeferredWork()
        case let .registrationFailed(reason):
            // Линия была зарегистрирована и ядро живо — это сбой очередного
            // обновления регистрации. Первый такой сбой не повод рвать линию.
            if lineStatus == .online, registrationGraceTask == nil, sipEngine.isRunning {
                beginRegistrationGrace(reason: reason)
            } else {
                failRegistration(reason: reason)
            }
        case let .incoming(phone, displayName):
            guard lineStatus.acceptsCalls else {
                // Ядро уже держит INVITE; без ответа вызывающий слушал бы гудки
                // до таймаута АТС. Других звонков нет (call_max_calls=1), поэтому
                // hangup отклоняет именно этот вызов.
                if case .idle = call.phase {
                    SIPDiagnosticMonitor.shared.record(
                        "app.incoming.rejected_line_unavailable",
                        details: ["line": lineStatus.diagnosticName]
                    )
                    _ = sipEngine.hangup()
                }
                return
            }
            var contact = database.contact(for: phone, suggestedName: displayName)
            upsertContactIntoMemory(contact)
            // Номер этого вызова как прислала АТС: метка линии («Sales-…»)
            // попадёт в звонок и историю, а набор её отбросит.
            contact.phone = phone
            call.handleIncoming(contact)
        case .outgoing, .ringing:
            break
        case .established:
            call.handleEngineEstablished()
        case let .closed(reason):
            call.handleEngineClosed(reason: reason)
        case let .message(sender, body):
            receiveSystemMessage(sender: sender, body: body, showMacNotification: settings.systemMessageNotificationsEnabled)
        case let .diagnostics(latencyMs, jitterMs, packetLossPercent):
            call.updateDiagnostics(latencyMs: latencyMs, jitterMs: jitterMs, packetLossPercent: packetLossPercent)
        case let .audioLevel(transmit, level):
            call.updateAudioLevel(transmit: transmit, level: level)
        case let .audioSpectrum(transmit, bands):
            call.updateAudioSpectrum(transmit: transmit, bands: bands)
        case let .stopped(unexpected, reason):
            cancelRegistrationGrace()
            guard unexpected, settings.lineShouldConnect else { return }
            playConnectionLossToneIfNeeded()
            lineStatus = .error
            lineStatusDetail = reason
            sipEngine.hardStop()
            call.handleEngineUnavailable(reason: reason)
            scheduleSIPReconnect()
        }
    }

    private func failRegistration(reason: String) {
        cancelRegistrationGrace()
        // Отказ регистрации не рвёт уже идущий разговор: звонок живёт своим
        // SIP-диалогом. Сигнал потери связи посреди разговора только пугает;
        // переподключение и так ждёт конца звонка, и если оно не удастся,
        // сигнал прозвучит уже в простое.
        if case .idle = call.phase {
            playConnectionLossToneIfNeeded()
        } else {
            SIPDiagnosticMonitor.shared.record(
                "app.connection_loss_tone.suppressed",
                details: ["call": call.phase.diagnosticName, "reason": reason]
            )
        }
        lineStatus = .error
        lineStatusDetail = reason
        scheduleSIPReconnect()
    }

    private func beginRegistrationGrace(reason: String) {
        let generation = connectionGeneration
        let retryDelay = registrationRetryDelay
        let remaining = max(.zero, registrationGracePeriod - retryDelay)
        // Линия остаётся online: ядро ещё живо, и входящий, пришедший в эти
        // секунды, не должен молча пропасть.
        lineStatusDetail = "Сбой обновления регистрации, повторяем…"
        SIPDiagnosticMonitor.shared.record("app.registration.grace_started", details: ["reason": reason])
        registrationGraceTask = Task { [weak self] in
            try? await Task.sleep(for: retryDelay)
            guard !Task.isCancelled, let self, self.connectionGeneration == generation else { return }
            self.sipEngine.refreshRegistration()
            try? await Task.sleep(for: remaining)
            guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            self.registrationGraceTask = nil
            SIPDiagnosticMonitor.shared.record("app.registration.grace_expired", details: ["reason": reason])
            self.failRegistration(reason: reason)
        }
    }

    private func cancelRegistrationGrace() {
        registrationGraceTask?.cancel()
        registrationGraceTask = nil
    }

    private func scheduleSIPReconnect() {
        guard settings.lineShouldConnect, networkAvailable, !shuttingDown else { return }
        reconnectTask?.cancel()
        reconnectAttempt += 1
        let delay = min(60, max(3, reconnectAttempt * 5))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.settings.lineShouldConnect, self.networkAvailable else { return }
            guard case .idle = self.call.phase else {
                self.scheduleSIPReconnect()
                return
            }
            self.reconnectLine(isRecovery: true)
        }
    }

    private func recoverStuckCallState() {
        guard callRecoveryTask == nil, !shuttingDown else { return }
        connectionGeneration = UUID()
        let generation = connectionGeneration
        SIPDiagnosticMonitor.shared.record("app.call_state.recovery_started")
        reconnectTask?.cancel()
        cancelRegistrationGrace()
        lineStatus = .reconnecting
        lineStatusDetail = "Восстановление состояния звонка"
        callRecoveryTask = Task { [weak self] in
            guard let self else { return }
            await self.sipEngine.stop()
            guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            self.callRecoveryTask = nil
            guard self.settings.lineShouldConnect, !self.shuttingDown else {
                self.lineStatus = .offline
                return
            }
            SIPDiagnosticMonitor.shared.record("app.call_state.recovery_reconnect")
            self.reconnectLine(isRecovery: true)
        }
    }

    // MARK: - Отложенные действия и сохранение

    func resumeDeferredWork() {
        guard !shuttingDown, callRecoveryTask == nil, case .idle = call.phase else { return }
        if settingsApplyPending, settings.lineShouldConnect, networkAvailable {
            settingsApplyPending = false
            reconnectLine(isRecovery: true)
            return
        }
        guard let request = pendingDial, settings.lineShouldConnect else { return }
        guard lineStatus == .online else {
            if lineStatus == .notConfigured || lineStatus == .offline { reconnectLine(isRecovery: true) }
            return
        }
        pendingDial = nil
        callNumber(request.phone, suggestedName: request.suggestedName)
        if case .dialing = call.phase, let reminderID = request.reminderID {
            database.completeReminder(id: reminderID)
            notifications.cancelReminder(id: reminderID)
            refreshReminders()
        }
    }

    func retrySaving() {
        database.retryPendingWrites()
        if database.writeError == nil { reload() }
        settings.retryPasswordPersistence()
    }

    private func playConnectionLossToneIfNeeded() {
        guard lineStatus == .online else { return }
        connectionLossTonePlayer.play(
            settings.disconnectCallTone,
            volume: settings.effectiveToneVolume
        )
    }

    private func handleIncomingCall(_ contact: Contact) {
        guard lineStatus.acceptsCalls else { return }
        section = .calls
        activateMainWindow()
        guard settings.incomingNotificationsEnabled else { return }
        if !notifications.authorizationGranted { notifications.requestAuthorization() }
        notifications.showIncoming(contact: contact, playsSound: false)
    }

    private func syncOutputVolumeGuard() {
        guard settings.outputVolumeGuardEnabled else {
            audioDevices.stopOutputVolumeGuard()
            return
        }
        switch call.phase {
        case .idle:
            audioDevices.endOutputVolumeGuard()
        default:
            audioDevices.beginOutputVolumeGuard(
                value: settings.outputVolume,
                selection: settings.selectedOutputDevice
            )
        }
    }

    var hasUnsavedChanges: Bool { storageError != nil || settings.passwordPersistenceError != nil }

    // MARK: - Завершение работы

    func resumeAfterCancelledShutdown() {
        shuttingDown = false
        if settings.lineShouldConnect { reconnectLine(isRecovery: true) }
    }

    func confirmExitIfNeeded() -> Bool {
        retrySaving()
        guard hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Есть несохранённые изменения"
        alert.informativeText = "Вернитесь в SIPL и повторите сохранение. При выходе несохранённые данные будут потеряны."
        alert.addButton(withTitle: "Вернуться в SIPL")
        alert.addButton(withTitle: "Выйти без сохранения")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func shutdown() async {
        shuttingDown = true
        connectionGeneration = UUID()
        pendingDial = nil
        call.endForShutdown()
        database.retryPendingWrites()
        reconnectTask?.cancel()
        cancelRegistrationGrace()
        callRecoveryTask?.cancel()
        callRecoveryTask = nil
        if settings.outputVolumeGuardEnabled {
            audioDevices.endOutputVolumeGuard()
        } else {
            audioDevices.stopOutputVolumeGuard()
        }
        await sipEngine.stop()
    }

    /// Синхронная остановка для момента завершения приложения: macOS не даёт
    /// асинхронным задачам закончиться при выходе, поэтому гасим ядро сразу.
    func emergencyShutdown() {
        shuttingDown = true
        pendingDial = nil
        call.endForShutdown()
        database.retryPendingWrites()
        reconnectTask?.cancel()
        cancelRegistrationGrace()
        callRecoveryTask?.cancel()
        callRecoveryTask = nil
        audioDevices.stopOutputVolumeGuard()
        sipEngine.emergencyStop()
    }

    // MARK: - Вспомогательное

    private func selectedAudioDeviceName(_ selection: String, devices: [AudioDeviceInfo]) -> String {
        guard selection != "system" else { return "" }
        return devices.first {
            $0.uid == selection || String($0.id) == selection || $0.name == selection
        }?.name ?? ""
    }

    private func boundedAudioGain(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private func requestMicrophoneAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphoneAccessDenied = false
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor in self?.microphoneAccessDenied = !granted }
            }
        case .denied, .restricted:
            microphoneAccessDenied = true
        @unknown default:
            microphoneAccessDenied = true
        }
    }
}
