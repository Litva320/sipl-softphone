import AppKit
import Darwin
import SwiftUI

@MainActor
private final class SIPLSingleInstanceGuard {
    static let shared = SIPLSingleInstanceGuard()

    private init() {}

    /// SIPL владеет фиксированными localhost-портами для управления ядром и
    /// спектра звука, поэтому две копии одновременно работать не могут.
    /// Приоритет всегда у установленного приложения: dev-сборки уступают ему,
    /// а если работает само установленное приложение — вторая его копия не
    /// запускается вовсе.
    func terminateIfAnotherInstanceIsRunning() {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let others = SIPLEngineProcessGuard
            .processIDs(runningExecutableNamed: "SIPL")
            .filter { $0 != currentPID }
            .sorted()
        guard !others.isEmpty else { return }

        let installedApps = NSRunningApplication
            .runningApplications(withBundleIdentifier: "ru.sipl.mac")
            .filter { $0.processIdentifier != currentPID }
        let currentIsInstalled = Bundle.main.bundleURL.pathExtension == "app"

        if currentIsInstalled {
            if let otherInstalled = installedApps.first {
                // Две копии установленного приложения не нужны: остаётся та,
                // что уже работала.
                otherInstalled.activate(options: [.activateAllWindows])
                NSApplication.shared.terminate(nil)
                return
            }
            // Установленное приложение главнее dev-сборок: просим их уйти.
            for pid in others {
                _ = kill(pid, SIGTERM)
            }
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        // Текущий процесс — dev-сборка. Уступает установленному приложению…
        if let installed = installedApps.first {
            installed.activate(options: [.activateAllWindows])
            FileHandle.standardError.write(Data("SIPL: уже запущено установленное приложение, выходим.\n".utf8))
            NSApplication.shared.terminate(nil)
            return
        }
        // …и более ранней копии самой dev-сборки.
        if let earliest = others.first, earliest < currentPID {
            FileHandle.standardError.write(Data("SIPL: другая копия уже работает, выходим.\n".utf8))
            NSApplication.shared.terminate(nil)
        }
    }
}

@MainActor
final class SIPLApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    private var terminationPending = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        guard !terminationPending else { return .terminateLater }
        guard model.confirmExitIfNeeded() else { return .terminateCancel }
        let explicitlyDiscarding = model.hasUnsavedChanges
        terminationPending = true
        Task { @MainActor in
            await model.shutdown()
            // The last call record can fail to save during shutdown itself.
            if !explicitlyDiscarding, model.hasUnsavedChanges, !model.confirmExitIfNeeded() {
                terminationPending = false
                model.resumeAfterCancelledShutdown()
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
@MainActor
struct SIPLApp: App {
    @NSApplicationDelegateAdaptor(SIPLApplicationDelegate.self) private var appDelegate
    private let windowWidth: CGFloat = 360
    private let windowHeight: CGFloat = 620

    @StateObject private var settings: AppSettings
    @StateObject private var model: AppModel
    @StateObject private var globalCallActionHotKey: GlobalCallActionHotKey

    init() {
        SIPLSingleInstanceGuard.shared.terminateIfAnotherInstanceIsRunning()
        let settings = AppSettings()
        let model = AppModel(settings: settings)
        _settings = StateObject(wrappedValue: settings)
        _model = StateObject(wrappedValue: model)
        _globalCallActionHotKey = StateObject(wrappedValue: GlobalCallActionHotKey())
    }

    var body: some Scene {
        Window("SIPL", id: "main") {
            MainView()
                .environmentObject(model)
                .environmentObject(settings)
                .preferredColorScheme(settings.theme.colorScheme)
                .frame(minWidth: 320, minHeight: 500)
                .onAppear {
                    appDelegate.model = model
                    globalCallActionHotKey.register()
                }
                .onOpenURL { url in
                    model.handleURL(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.emergencyShutdown()
                }
                .onReceive(NotificationCenter.default.publisher(for: .siplGlobalCallActionRequested)) { _ in
                    model.handleGlobalCallAction()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: windowWidth, height: windowHeight)
        .commands {
            CommandMenu("Звонок") {
                Button(enterCommandTitle) {
                    handleEnterCommand()
                }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(enterCommandDisabled)

                Button(model.call.isMuted ? "Включить микрофон (M)" : "Выключить микрофон (M)") {
                    model.call.toggleMute()
                }
                .disabled({
                    if case .connected = model.call.phase { return false }
                    return true
                }())
            }
        }

        MenuBarExtra {
            SIPLMenuBarView(model: model, settings: settings)
        } label: {
            SIPLMenuBarSymbol()
                .frame(width: 18, height: 18)
                .accessibilityLabel("SIPL")
        }
    }

    private var enterCommandTitle: String {
        if case .incoming = model.call.phase { return "Принять входящий" }
        if case .dialing = model.call.phase { return "Отменить вызов" }
        if case .connected = model.call.phase { return "Завершить звонок" }
        return "Позвонить"
    }

    private var enterCommandDisabled: Bool {
        switch model.call.phase {
        case .incoming, .dialing, .connected: false
        case .idle: dialablePhone(model.call.dialText) == nil
        }
    }

    private func handleEnterCommand() {
        switch model.call.phase {
        case .incoming:
            model.call.acceptIncoming()
        case .idle:
            guard dialablePhone(model.call.dialText) != nil else { return }
            model.callNumber(model.call.dialText)
        case .dialing, .connected:
            model.endCurrentCall()
        }
    }

}

private struct SIPLMenuBarSymbol: View {
    var body: some View {
        GeometryReader { proxy in
            let lineWidth = max(1.6, proxy.size.width * 0.13)

            ZStack {
                SIPLMenuBarSPath()
                    .stroke(
                        .primary,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                    )

                SIPLMenuBarOrbitPath()
                    .stroke(
                        .primary,
                        style: StrokeStyle(lineWidth: max(1, lineWidth * 0.48), lineCap: .round)
                    )
            }
            .padding(proxy.size.width * 0.07)
        }
    }
}

private struct SIPLMenuBarSPath: Shape {
    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        var path = Path()

        path.move(to: CGPoint(x: width * 0.83, y: height * 0.17))
        path.addCurve(
            to: CGPoint(x: width * 0.22, y: height * 0.40),
            control1: CGPoint(x: width * 0.66, y: height * 0.03),
            control2: CGPoint(x: width * 0.19, y: height * 0.13)
        )
        path.addCurve(
            to: CGPoint(x: width * 0.73, y: height * 0.62),
            control1: CGPoint(x: width * 0.21, y: height * 0.58),
            control2: CGPoint(x: width * 0.78, y: height * 0.42)
        )
        path.addCurve(
            to: CGPoint(x: width * 0.17, y: height * 0.84),
            control1: CGPoint(x: width * 0.72, y: height * 0.83),
            control2: CGPoint(x: width * 0.37, y: height * 1.0)
        )

        return path
    }
}

private struct SIPLMenuBarOrbitPath: Shape {
    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        var path = Path()

        path.move(to: CGPoint(x: width * 0.18, y: height * 0.24))
        path.addCurve(
            to: CGPoint(x: width * 0.83, y: height * 0.24),
            control1: CGPoint(x: width * 0.35, y: height * 0.07),
            control2: CGPoint(x: width * 0.66, y: height * 0.07)
        )
        path.move(to: CGPoint(x: width * 0.17, y: height * 0.77))
        path.addCurve(
            to: CGPoint(x: width * 0.82, y: height * 0.77),
            control1: CGPoint(x: width * 0.36, y: height * 0.94),
            control2: CGPoint(x: width * 0.65, y: height * 0.94)
        )

        return path
    }
}

private struct SIPLMenuBarView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        Button {
            model.section = .calls
            model.activateMainWindow()
        } label: {
            Label("Открыть SIPL", systemImage: "macwindow")
        }

        Divider()

        Button {
            settings.autoAnswerEnabled.toggle()
        } label: {
            Label(
                settings.autoAnswerEnabled ? "Автоприём включён" : "Автоприём выключен",
                systemImage: settings.autoAnswerEnabled ? "bolt.fill" : "bolt.slash"
            )
        }

        if let lastCall = model.calls.first {
            Button {
                model.section = .calls
                model.activateMainWindow()
                model.callNumber(lastCall.phone)
            } label: {
                Label("Перезвонить: \(lastCall.phone)", systemImage: "arrow.counterclockwise")
            }
        }

        if let next = model.reminders.first {
            Button {
                model.selectedContactID = next.contactID
                model.section = .history
                model.activateMainWindow()
            } label: {
                Label("Напоминание: \(next.fireAt.formatted(date: .omitted, time: .shortened))", systemImage: "bell.fill")
            }
        }

        Divider()

        Button("Завершить SIPL") {
            NSApplication.shared.terminate(nil)
        }
    }
}
