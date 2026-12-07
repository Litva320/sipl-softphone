import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Handles Return and the in-call M shortcut before a focused text control can
/// consume them. This keeps call actions local to SIPL without installing a
/// global keyboard hook; M remains available for normal note editing.
struct EnterHangupMonitor: NSViewRepresentable {
    @ObservedObject var call: CallCoordinator
    let onEnter: () -> Void
    let onMute: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(call: call, onEnter: onEnter, onMute: onMute)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.call = call
        context.coordinator.onEnter = onEnter
        context.coordinator.onMute = onMute
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: @unchecked Sendable {
        var call: CallCoordinator
        var onEnter: () -> Void
        var onMute: () -> Void
        private var monitor: Any?

        init(call: CallCoordinator, onEnter: @escaping () -> Void, onMute: @escaping () -> Void) {
            self.call = call
            self.onEnter = onEnter
            self.onMute = onMute
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let hasSystemModifier = !modifiers.intersection([.command, .control, .option, .function]).isEmpty

                if event.keyCode == UInt16(kVK_ANSI_M), !hasSystemModifier {
                    let shouldMute = MainActor.assumeIsolated {
                        guard let self,
                              !self.call.noteEditorFocused,
                              case .connected = self.call.phase else { return false }
                        self.onMute()
                        return true
                    }
                    if shouldMute { return nil }
                }

                guard event.keyCode == 36 || event.keyCode == 76 else {
                    return event
                }

                // Local monitors only receive events while this application is
                // active. The callback is delivered on the main thread.
                let shouldHangUp = MainActor.assumeIsolated {
                    guard let self else { return false }
                    switch self.call.phase {
                    case .dialing, .connected:
                        self.onEnter()
                        return true
                    default:
                        return false
                    }
                }
                return shouldHangUp ? nil : event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
