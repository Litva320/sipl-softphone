import Foundation
import Network
#if canImport(Darwin)
import Darwin
#endif

@MainActor
final class SIPCoreService: ObservableObject, SIPEngine {
    var onEvent: ((SIPEngineEvent) -> Void)?

    private let controlPort: UInt16 = 54_444
    private let audioSpectrumPort: UInt16 = 54_445
    /// Разумный предел длины кадра ctrl_tcp: защищает парсер от абсурдных
    /// чисел в битом потоке.
    private var lifecycleTask: Task<Void, Never>?
    private var retiringProcesses: [Process] = []
    private var commandCompletions: [String: (SIPCommandResult) -> Void] = [:]
    private var frameTimeoutTask: Task<Void, Never>?
    private var controlSessionID = UUID()
    private var process: Process?
    private var outputPipe: Pipe?
    private var controlConnection: NWConnection?
    private var connectingControl: NWConnection?
    private var audioSpectrumReceiver: AudioSpectrumReceiver?
    private var receiveBuffer = Data()
    private var connectTask: Task<Void, Never>?
    private var registrationTimeoutTask: Task<Void, Never>?
    private var currentConfiguration: SIPAccountConfiguration?
    private var activePIDFileURL: URL?
    private var launchGeneration = UUID()
    private var intentionalStop = false
    private var accountCreated = false
    private var recentLog = ""
    private var controlAttempts = 0
    private var activeControlAttempt: UUID?
    private var activeRunID: UUID?
    private var pendingCommands: [String: String] = [:]
    private var pendingCommandContexts: [String: String] = [:]

    var isRunning: Bool { process?.isRunning == true }

    deinit {
        frameTimeoutTask?.cancel()
        connectTask?.cancel()
        registrationTimeoutTask?.cancel()
        connectingControl?.cancel()
        controlConnection?.cancel()
        audioSpectrumReceiver?.cancel()
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        if process?.isRunning == true { process?.terminate() }
    }

    func start(configuration: SIPAccountConfiguration) {
        SIPDiagnosticMonitor.shared.record("engine.start.requested")
        let previousTask = lifecycleTask
        let previousProcess = process
        retainForTermination(previousProcess)
        resetSessionState()
        let generation = launchGeneration
        lifecycleTask = Task { [weak self] in
            await previousTask?.value
            if let previousProcess { await Self.terminate(previousProcess) }
            guard let self, self.launchGeneration == generation else { return }
            await self.launch(configuration: configuration)
            if self.launchGeneration == generation { self.lifecycleTask = nil }
        }
    }

    private func launch(configuration: SIPAccountConfiguration) async {
        guard configuration.isComplete else {
            onEvent?(.registrationFailed("Заполните сервер, логин и пароль"))
            return
        }
        guard let executableURL = engineExecutableURL,
              let moduleURL = engineModuleURL,
              FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            onEvent?(.registrationFailed("SIP-ядро не найдено в приложении"))
            return
        }

        let generation = launchGeneration
        var launchedProcess: Process?
        do {
            let configDirectory = try prepareConfiguration(modulePath: moduleURL.path, configuration: configuration)
            let pidFileURL = SIPLEngineProcessGuard.pidFileURL(in: configDirectory)
            activePIDFileURL = pidFileURL
            let cleaned = await SIPLEngineProcessGuard.cleanupStaleProcesses(
                executablePath: executableURL.path,
                pidFileURL: pidFileURL
            )
            guard launchGeneration == generation else { return }
            guard cleaned else {
                onEvent?(.registrationFailed("Предыдущее SIP-ядро не удалось завершить"))
                return
            }
            // Пока шла чистка, сеанс могли запустить заново — тогда этот запуск
            // отменяется, чтобы не плодить второй движок.
            guard !Task.isCancelled, launchGeneration == generation else { return }

            startAudioSpectrumListener()
            currentConfiguration = configuration
            intentionalStop = false
            accountCreated = false
            recentLog = ""

            let process = Process()
            launchedProcess = process
            let runID = UUID()
            let output = Pipe()
            process.executableURL = executableURL
            process.arguments = ["-f", configDirectory.path, "-a", "SIPL/0.1", "-c"]
            process.standardOutput = output
            process.standardError = output
            outputPipe = output
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                // FileHandle invokes readabilityHandler continuously after the
                // child closes its stdout/stderr pipe. Detach it at EOF or the
                // SIPL process spins at 100% CPU calling availableData.
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                guard let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    guard self?.activeRunID == runID else { return }
                    self?.captureLog(text)
                }
            }
            process.terminationHandler = { [weak self] process in
                Task { @MainActor in
                    SIPLEngineProcessGuard.clearIfOwned(
                        pid: process.processIdentifier,
                        at: pidFileURL
                    )
                    self?.processDidTerminate(status: process.terminationStatus, runID: runID)
                }
            }
            self.process = process
            activeRunID = runID
            try process.run()
            SIPDiagnosticMonitor.shared.record(
                "engine.process.started",
                details: ["pid": String(process.processIdentifier)]
            )
            try SIPLEngineProcessGuard.record(pid: process.processIdentifier, at: pidFileURL)
            beginControlConnection()
        } catch {
            SIPDiagnosticMonitor.shared.record(
                "engine.process.start_failed",
                details: ["error": error.localizedDescription]
            )
            // If PID-file creation fails after baresip has started, terminate
            // that exact child before reporting the launch failure.
            if let launchedProcess {
                await SIPCoreService.terminate(launchedProcess)
            }
            guard launchGeneration == generation else { return }
            process = nil
            activeRunID = nil
            detachOutputHandler()
            onEvent?(.registrationFailed("Не удалось запустить SIP: \(error.localizedDescription)"))
        }
    }

    func stop() async {
        SIPDiagnosticMonitor.shared.record("engine.stop.requested")
        let previousTask = lifecycleTask
        let engine = process
        retainForTermination(engine)
        let connection = controlConnection
        let hadRegistration = accountCreated
        // Invalidate launches immediately, but allow the captured connection
        // to deliver the unregister response until a newer session replaces it.
        launchGeneration = UUID()
        let generation = launchGeneration
        intentionalStop = true
        activeRunID = nil
        activeControlAttempt = nil
        connectingControl?.cancel()
        connectingControl = nil
        connectTask?.cancel()
        registrationTimeoutTask?.cancel()
        process = nil
        stopAudioSpectrumListener()
        detachOutputHandler()
        let task = Task { [weak self] in
            await previousTask?.value
            if let self, self.launchGeneration == generation,
               hadRegistration, engine?.isRunning == true {
                if let token = self.sendCommand("uareg", params: EngineConfigWriter.uaregParams(interval: 0)) {
                    _ = await self.waitForCommandResponse(token: token, timeout: 2)
                }
            }
            connection?.cancel()
            if let engine { await Self.terminate(engine) }
            guard let self, self.launchGeneration == generation else { return }
            self.resetSessionState()
            self.lifecycleTask = nil
            self.onEvent?(.stopped(unexpected: false, reason: "Офлайн"))
        }
        lifecycleTask = task
        await task.value
    }

    /// Синхронная аварийная остановка для момента выхода из приложения.
    /// macOS завершает программу, не давая асинхронным задачам закончиться,
    /// поэтому при выходе гасим ядро прямо здесь: блокировка главного потока
    /// на ~1 секунду в этот момент незаметна, зато движок гарантированно умрёт
    /// и не останется «сиротой», держащим порты и регистрацию на АТС.
    func emergencyStop() {
        launchGeneration = UUID()
        controlSessionID = UUID()
        frameTimeoutTask?.cancel()
        commandCompletions.removeAll()
        connectTask?.cancel()
        registrationTimeoutTask?.cancel()
        activeControlAttempt = nil
        intentionalStop = true
        detachOutputHandler()
        stopAudioSpectrumListener()

        let engine = process
        let hadRegistration = accountCreated

        // Лучшее прощание из возможного: команда уходит, короткая пауза даёт
        // ядру шанс отправить REGISTER с нулёвым временем жизни на сервер.
        if hadRegistration, controlConnection != nil, engine?.isRunning == true {
            sendCommand("uareg", params: EngineConfigWriter.uaregParams(interval: 0))
            usleep(250_000)
        }
        connectingControl?.cancel()
        connectingControl = nil
        controlConnection?.cancel()
        controlConnection = nil
        receiveBuffer.removeAll()
        pendingCommands.removeAll()
        pendingCommandContexts.removeAll()

        retainForTermination(engine)
        for engine in retiringProcesses {
            if engine.isRunning {
                engine.terminate()
                let deadline = Date().addingTimeInterval(0.7)
                while engine.isRunning, Date() < deadline {
                    usleep(20_000)
                }
                if engine.isRunning {
                    _ = Darwin.kill(engine.processIdentifier, SIGKILL)
                    engine.waitUntilExit()
                }
            }
            if let pidFileURL = activePIDFileURL {
                SIPLEngineProcessGuard.clearIfOwned(pid: engine.processIdentifier, at: pidFileURL)
            }
        }
        retiringProcesses.removeAll()
        process = nil
        activeRunID = nil
        accountCreated = false
        currentConfiguration = nil
    }

    /// Быстрая остановка без ожиданий: когда интернет недоступен (прощаться
    /// не с кем) или движок вот-вот будет перезапущен.
    func hardStop() {
        SIPDiagnosticMonitor.shared.record("engine.hard_stop.requested")
        let previousTask = lifecycleTask
        let engine = process
        retainForTermination(engine)
        resetSessionState()
        let generation = launchGeneration
        lifecycleTask = Task { [weak self] in
            await previousTask?.value
            if let engine { await Self.terminate(engine) }
            if self?.launchGeneration == generation { self?.lifecycleTask = nil }
        }
    }

    private func retainForTermination(_ engine: Process?) {
        retiringProcesses.removeAll { !$0.isRunning }
        if let engine, engine.isRunning, !retiringProcesses.contains(where: { $0 === engine }) {
            retiringProcesses.append(engine)
        }
    }

    /// Сбрасывает состояние сеанса синхронно и мгновенно; завершение самого
    /// процесса при этом не ожидается.
    private func resetSessionState() {
        launchGeneration = UUID()
        controlSessionID = UUID()
        frameTimeoutTask?.cancel()
        frameTimeoutTask = nil
        commandCompletions.removeAll()
        intentionalStop = true
        detachOutputHandler()
        stopAudioSpectrumListener()
        connectTask?.cancel()
        connectTask = nil
        registrationTimeoutTask?.cancel()
        registrationTimeoutTask = nil
        activeControlAttempt = nil
        connectingControl?.cancel()
        connectingControl = nil
        controlConnection?.cancel()
        controlConnection = nil
        receiveBuffer.removeAll()
        pendingCommands.removeAll()
        pendingCommandContexts.removeAll()
        activeRunID = nil
        process = nil
        accountCreated = false
        recentLog = ""
        currentConfiguration = nil
    }

    /// Завершает дочерний процесс, не занимая главный поток: между проверками
    /// задача приостанавливается вместо активного ожидания.
    static func terminate(_ process: Process) async {
        guard process.isRunning else { return }
        process.terminate()

        let deadline = Date().addingTimeInterval(1.0)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    func refreshRegistration() {
        guard accountCreated, process?.isRunning == true, controlConnection != nil else { return }
        SIPDiagnosticMonitor.shared.record("engine.registration_refresh.requested")
        sendCommand(
            "uareg",
            params: EngineConfigWriter.uaregParams(interval: EngineConfigWriter.registrationInterval),
            monitoringContext: "registration_refresh"
        )
    }

    func dial(_ phone: String, completion: @escaping (SIPCommandResult) -> Void) {
        guard let configuration = currentConfiguration else {
            completion(.failure("Линия не готова"))
            return
        }
        guard let number = dialablePhone(phone) else {
            completion(.failure("Не удалось распознать номер"))
            return
        }
        // «#» в SIP-URI начинает фрагмент, поэтому служебные коды экранируем.
        let user = number.replacingOccurrences(of: "#", with: "%23")
        let target = "sip:\(user)@\(EngineConfigWriter.normalizedDomain(configuration))"
        sendCommand("dial", params: target, completion: completion)
    }

    func answer(completion: @escaping (SIPCommandResult) -> Void) {
        sendCommand("accept", completion: completion)
    }

    @discardableResult
    func hangup() -> Bool {
        sendCommand("hangup") != nil
    }

    func setMuted(_ muted: Bool, completion: @escaping (SIPCommandResult) -> Void) {
        sendCommand("mute", params: muted ? "yes" : "no", completion: completion)
    }

    func sendDTMF(_ digit: String, completion: @escaping (SIPCommandResult) -> Void) {
        sendCommand("sndcode", params: digit, completion: completion)
    }

    private var engineExecutableURL: URL? {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.resourceURL?.appendingPathComponent("SIPEngine/bin/baresip")
        }
        let developmentURL = URL(fileURLWithPath: "/opt/homebrew/bin/baresip")
        return FileManager.default.fileExists(atPath: developmentURL.path) ? developmentURL : nil
    }

    private var engineModuleURL: URL? {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.resourceURL?.appendingPathComponent("SIPEngine/modules")
        }
        let developmentURL = URL(fileURLWithPath: "/opt/homebrew/lib/baresip/modules")
        return FileManager.default.fileExists(atPath: developmentURL.path) ? developmentURL : nil
    }

    private var audioResourceURL: URL? {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.resourceURL?.appendingPathComponent("SIPEngine/audio")
        }
        let developmentURL = URL(fileURLWithPath: "/opt/homebrew/share/baresip")
        return FileManager.default.fileExists(atPath: developmentURL.path) ? developmentURL : nil
    }

    private func prepareConfiguration(modulePath: String, configuration: SIPAccountConfiguration) throws -> URL {
        let manager = FileManager.default
        let directory = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("SIPL/SIPEngine", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let audioPath = audioResourceURL?.path ?? ""
        let config = EngineConfigWriter.configFile(
            configuration: configuration,
            modulePath: modulePath,
            audioPath: audioPath,
            controlPort: controlPort
        )
        let configURL = directory.appendingPathComponent("config")
        try config.write(to: configURL, atomically: true, encoding: .utf8)
        try "".write(to: directory.appendingPathComponent("accounts"), atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        return directory
    }

    private func beginControlConnection() {
        connectTask?.cancel()
        controlAttempts = 0
        attemptControlConnection()
    }

    private func attemptControlConnection() {
        guard process?.isRunning == true else { return }
        let attemptID = UUID()
        activeControlAttempt = attemptID
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: controlPort)!, using: .tcp)
        connectingControl = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.activeControlAttempt == attemptID else {
                    if self?.controlConnection !== connection {
                        connection.stateUpdateHandler = nil
                        connection.cancel()
                    }
                    return
                }
                switch state {
                case .ready:
                    self.activeControlAttempt = nil
                    self.connectingControl = nil
                    connection.stateUpdateHandler = nil
                    self.controlConnection?.cancel()
                    self.controlConnection = connection
                    self.receiveBuffer.removeAll(keepingCapacity: true)
                    self.controlSessionID = UUID()
                    self.receiveNextFrame()
                    self.onEvent?(.engineReady)
                    self.createAccountIfNeeded()
                // Когда baresip только запущен, ctrl_tcp ещё может не успеть
                // открыть порт. NWConnection в этом случае приходит в waiting,
                // а не всегда в failed. Повторяем подключение в обоих случаях.
                case .waiting, .failed, .cancelled:
                    self.activeControlAttempt = nil
                    self.connectingControl = nil
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    self.scheduleControlRetry()
                default: break
                }
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
    }

    private func scheduleControlRetry() {
        guard process?.isRunning == true, !intentionalStop else { return }
        controlAttempts += 1
        guard controlAttempts < 40 else {
            onEvent?(.registrationFailed("SIP-ядро запущено, но не отвечает"))
            return
        }
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(125))
            guard !Task.isCancelled else { return }
            self?.attemptControlConnection()
        }
    }

    private func createAccountIfNeeded() {
        guard !accountCreated, let configuration = currentConfiguration else { return }
        accountCreated = true
        sendCommand("uanew", params: EngineConfigWriter.accountAOR(configuration))
        registrationTimeoutTask?.cancel()
        registrationTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled,
                  let self,
                  self.accountCreated,
                  self.process?.isRunning == true else { return }
            self.onEvent?(.registrationFailed("АТС не ответила за 12 секунд. Проверьте пароль или доступ к серверу."))
        }
    }

    private func receiveNextFrame() {
        guard let connection = controlConnection else { return }
        let session = controlSessionID
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.controlSessionID == session,
                      self.controlConnection === connection else { return }
                if let data {
                    self.receiveBuffer.append(data)
                    do {
                        let frames = try CtrlTcpProtocol.extractFrames(from: &self.receiveBuffer)
                        for payload in frames {
                            guard self.controlSessionID == session else { return }
                            self.handlePayload(payload)
                        }
                        guard self.controlSessionID == session else { return }
                        // A completed frame gives a new partial frame its own deadline.
                        if !frames.isEmpty || self.receiveBuffer.isEmpty {
                            self.frameTimeoutTask?.cancel()
                            self.frameTimeoutTask = nil
                        }
                        if !self.receiveBuffer.isEmpty, self.frameTimeoutTask == nil {
                            self.frameTimeoutTask = Task { [weak self] in
                                try? await Task.sleep(for: .seconds(5))
                                guard !Task.isCancelled, let self,
                                      self.controlSessionID == session else { return }
                                self.controlFailed("Не завершено сообщение SIP-ядра")
                            }
                        }
                    } catch {
                        self.controlFailed("Повреждено сообщение SIP-ядра")
                        return
                    }
                }
                guard self.controlSessionID == session else { return }
                if error == nil, !complete {
                    self.receiveNextFrame()
                } else if !self.intentionalStop {
                    self.controlFailed("Потеряно управление SIP-ядром")
                }
            }
        }
    }

    private func controlFailed(_ reason: String) {
        controlSessionID = UUID()
        connectingControl?.cancel()
        connectingControl = nil
        controlConnection?.cancel()
        controlConnection = nil
        frameTimeoutTask?.cancel()
        frameTimeoutTask = nil
        receiveBuffer.removeAll()
        let callbacks = Array(commandCompletions.values)
        commandCompletions.removeAll()
        pendingCommands.removeAll()
        pendingCommandContexts.removeAll()
        // Report transport loss first: callers invalidate their call session.
        onEvent?(.stopped(unexpected: true, reason: reason))
        callbacks.forEach { $0(.uncertain(reason)) }
    }

    private func handlePayload(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if object["response"] as? Bool == true {
            let token = object["token"] as? String ?? ""
            let command = pendingCommands.removeValue(forKey: token)
            let context = pendingCommandContexts.removeValue(forKey: token)
            let isOK = object["ok"] as? Bool ?? false
            var details = ["command": command ?? "unknown", "ok": String(isOK)]
            if let context { details["context"] = context }
            if command == "listcalls",
               let responseText = object["data"] as? String,
               let activeCalls = CtrlTcpProtocol.activeCallCount(fromListCallsResponse: responseText) {
                details["active_calls"] = String(activeCalls)
            }
            SIPDiagnosticMonitor.shared.record(
                "control.response",
                details: details
            )
            let completion = commandCompletions.removeValue(forKey: token)
            completion?(isOK ? .success : .failure("SIP-ядро отклонило команду"))
            if command == "uanew", !isOK {
                registrationTimeoutTask?.cancel()
                registrationTimeoutTask = nil
                let data = redacted(object["data"] as? String ?? "Не удалось создать SIP-учётную запись")
                onEvent?(.registrationFailed(data))
            }
            return
        }
        if let event = CtrlTcpProtocol.decodeEventObject(object) {
            switch event {
            case .audioLevel, .audioSpectrum, .diagnostics:
                break
            default:
                var details = ["type": event.diagnosticName]
                if let reason = event.diagnosticReason { details["reason"] = reason }
                SIPDiagnosticMonitor.shared.record("engine.event", details: details)
            }
            if Self.shouldRecordOutputTail(for: event) {
                recordOutputTail(context: event.diagnosticName)
            }
            switch event {
            case .registered, .registrationFailed:
                registrationTimeoutTask?.cancel()
                registrationTimeoutTask = nil
            default:
                break
            }
            onEvent?(event)
        }
    }

    @discardableResult
    private func sendCommand(
        _ command: String,
        params: String? = nil,
        monitoringContext: String? = nil,
        completion: ((SIPCommandResult) -> Void)? = nil
    ) -> String? {
        guard let controlConnection else {
            completion?(.failure("Нет соединения с SIP-ядром"))
            SIPDiagnosticMonitor.shared.record(
                "control.command.not_sent",
                details: ["command": command, "reason": "no_connection"]
            )
            return nil
        }
        let token = UUID().uuidString
        var object: [String: String] = ["command": command, "token": token]
        if let params, !params.isEmpty { object["params"] = params }
        guard let payload = try? JSONSerialization.data(withJSONObject: object) else {
            completion?(.failure("Не удалось подготовить команду"))
            return nil
        }
        commandCompletions[token] = completion
        pendingCommands[token] = command
        if let monitoringContext { pendingCommandContexts[token] = monitoringContext }
        var details = ["command": command]
        if let monitoringContext { details["context"] = monitoringContext }
        SIPDiagnosticMonitor.shared.record("control.command.sent", details: details)
        // Ответ может не прийти вовсе; снимаем токен по таймауту, чтобы
        // словарь не рос бесконечно.
        let session = controlSessionID
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            guard let self, self.controlSessionID == session else { return }
            if let timedOutCommand = self.pendingCommands.removeValue(forKey: token) {
                let context = self.pendingCommandContexts.removeValue(forKey: token)
                self.commandCompletions.removeValue(forKey: token)?(.uncertain("SIP-ядро не подтвердило команду"))
                var details = ["command": timedOutCommand]
                if let context { details["context"] = context }
                SIPDiagnosticMonitor.shared.record(
                    "control.command.timeout",
                    details: details
                )
            }
        }
        let frame = CtrlTcpProtocol.encodeFrame(payload)
        controlConnection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.controlSessionID == session else { return }
                self.controlFailed("Не удалось отправить команду SIP-ядру")
            }
        })
        return token
    }

    /// Ждёт ответа ядра на команду с указанным токеном. Ожидание — с
    /// приостановкой потока, интерфейс остаётся отзывчивым.
    private func waitForCommandResponse(token: String, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return false }
            if pendingCommands[token] == nil { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return false
    }

    /// Сбой регистрации или обрыв звонка не по нажатию пользователя.
    static func shouldRecordOutputTail(for event: SIPEngineEvent) -> Bool {
        switch event {
        case .registrationFailed:
            return true
        case let .closed(reason):
            let normal = ["", "Rejected by user", "Connection closed"]
            return !normal.contains(reason.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return false
        }
    }

    /// Хвост вывода baresip (там SIP-коды ответов АТС) — в журнал на диске,
    /// иначе он живёт только в памяти и пропадает при перезапуске ядра.
    private func recordOutputTail(context: String) {
        let tail = recentLog.suffix(900).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return }
        SIPDiagnosticMonitor.shared.record(
            "engine.output_tail",
            details: ["context": context, "output": String(tail)]
        )
    }

    private func captureLog(_ text: String) {
        recentLog.append(redacted(text))
        if recentLog.count > 4_000 { recentLog = String(recentLog.suffix(4_000)) }
    }

    private func startAudioSpectrumListener() {
        guard audioSpectrumReceiver == nil else { return }
        guard let receiver = AudioSpectrumReceiver(
            port: audioSpectrumPort,
            onPacket: { [weak self] packet in
                // This callback runs on the audio-spectrum queue. The explicit
                // MainActor hop prevents Swift's isolation assertion from
                // treating the dispatch-source queue as the main queue.
                Task { @MainActor [weak self] in
                    self?.handleAudioSpectrumPacket(packet)
                }
            }
        ) else { return }
        audioSpectrumReceiver = receiver
        receiver.start()
    }

    private func stopAudioSpectrumListener() {
        audioSpectrumReceiver?.cancel()
        audioSpectrumReceiver = nil
    }

    private func handleAudioSpectrumPacket(_ data: Data) {
        guard let decoded = CtrlTcpProtocol.decodeAudioSpectrumPacket(data) else { return }
        onEvent?(.audioSpectrum(transmit: decoded.transmit, bands: decoded.bands))
    }

    private func redacted(_ text: String) -> String {
        var safeText = text
        if let password = currentConfiguration?.password, !password.isEmpty {
            safeText = safeText.replacingOccurrences(of: password, with: "••••••")
        }
        safeText = safeText.replacingOccurrences(
            of: #"auth_pass=(\"(?:\\.|[^\"])*\"|[^;\s>]+)"#,
            with: "auth_pass=••••••",
            options: .regularExpression
        )
        return safeText
    }

    private func processDidTerminate(status: Int32, runID: UUID) {
        guard activeRunID == runID else { return }
        detachOutputHandler()
        let wasIntentional = intentionalStop
        activeRunID = nil
        process = nil
        controlSessionID = UUID()
        connectingControl?.cancel()
        connectingControl = nil
        controlConnection?.cancel()
        controlConnection = nil
        commandCompletions.removeAll()
        frameTimeoutTask?.cancel()
        SIPDiagnosticMonitor.shared.record(
            "engine.process.terminated",
            details: ["status": String(status), "intentional": String(wasIntentional)]
        )
        guard !wasIntentional else { return }
        recordOutputTail(context: "engine_terminated")
        let reason = recentLog.split(separator: "\n").suffix(2).joined(separator: " ")
        onEvent?(.stopped(unexpected: true, reason: reason.isEmpty ? "SIP-ядро остановлено (\(status))" : reason))
    }

    private func detachOutputHandler() {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        outputPipe = nil
    }
}
