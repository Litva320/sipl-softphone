import AppKit
import SwiftUI

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @State private var keypadPresented = false
    @State private var quickDialPresented = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .fixedSize(horizontal: false, vertical: true)
            if let error = model.storageError ?? settings.passwordPersistenceError {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error)
                    Button("Повторить сохранение") { model.retrySaving() }
                }
                .font(.caption)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12))
            }
            if model.settingsApplyPending {
                Text("Настройки применятся после звонка")
                    .font(.caption).padding(6)
            }
            if model.pendingDial != nil, model.call.phase != .idle {
                HStack {
                    Text("Обратный вызов ожидает завершения разговора")
                    Button("Отменить") { model.cancelPendingDial() }
                }.font(.caption).padding(6)
            }
            Group {
                switch model.section {
                case .calls:
                    VStack(spacing: 0) {
                        AudioDeviceBar(audioDevices: model.audioDevices)
                        callsHome
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .history: HistoryView()
                case .settings: SettingsView(audioDevices: model.audioDevices)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            bottomNavigation
                .fixedSize(horizontal: false, vertical: true)
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { model.operationError != nil },
            set: { if !$0 { model.operationError = nil } }
        )) {
            Button("Понятно") { model.operationError = nil }
        } message: { Text(model.operationError ?? "") }
        .background(AppBackground())
        .foregroundStyle(.primary)
        .background(EnterHangupMonitor(
            call: model.call,
            onEnter: { model.endCurrentCall() },
            onMute: { model.call.toggleMute() }
        ))
        .onChange(of: model.call.phase) { _, phase in
            keypadPresented = false
            quickDialPresented = false
            if !isCallIdle { model.closeSystemMessages() }
            if case .incoming = phase {
                model.section = .calls
            }
        }
        .onChange(of: model.section) { _, section in
            keypadPresented = false
            quickDialPresented = false
            if section != .calls { model.closeSystemMessages() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("SIPL")
                .font(SIPLFont.system(size: 21, weight: .black, design: .rounded))
                .tracking(-1)
            Spacer()
            HStack(spacing: 7) {
                Circle()
                    .fill(lineStatusColor)
                    .frame(width: 7, height: 7)
                Text(model.lineStatus.title)
                    .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(lineStatusColor)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Color.primary.opacity(0.06))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                Task { await model.setLineAvailability(!settings.lineShouldConnect) }
            }
            .help("Двойной клик: \(settings.lineShouldConnect ? "отключить" : "подключить") линию")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(model.lineStatus.title). Двойной клик переключает линию")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                Task { await model.setLineAvailability(!settings.lineShouldConnect) }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .overlay(alignment: .bottom) { Divider().opacity(0.7) }
    }

    private var lineStatusColor: Color {
        switch model.lineStatus {
        case .online: SIPLPalette.accentDeep
        case .connecting, .reconnecting: SIPLPalette.warning
        case .notConfigured: SIPLPalette.warning
        case .error: SIPLPalette.danger
        case .offline: .secondary
        }
    }

    private var callsHome: some View {
        Group {
            if !isCallIdle {
                ActiveCallScreen(call: model.call)
                    .transition(.opacity)
            } else if model.pendingDial != nil {
                CallPanelView(call: model.call, keypadPresented: $keypadPresented, quickDialPresented: $quickDialPresented)
                    .frame(height: 226)
                    .transition(.opacity)
            } else {
                ZStack {
                    VStack(spacing: 0) {
                    CallPanelView(call: model.call, keypadPresented: $keypadPresented, quickDialPresented: $quickDialPresented)
                        .frame(height: CallPanelView.idleHeight)
                    HStack {
                        Text("ПОСЛЕДНИЕ ЗВОНКИ")
                        Spacer()
                        Button { model.section = .history } label: {
                            Text("ВСЕ  ›")
                                .frame(width: 62, height: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(SIPLHoverButtonStyle())
                    }
                    .font(SIPLFont.system(size: 11, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .overlay(alignment: .bottom) { Divider().opacity(0.7) }

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.calls.prefix(8))) { call in
                                ReferenceCallRow(call: call)
                                if model.selectedContactDetailVisible,
                                   model.selectedCallID == call.id {
                                    ContactDetailView()
                                        .frame(maxWidth: .infinity)
                                        .background(Color.primary.opacity(0.025))
                                        .overlay(alignment: .top) {
                                            Rectangle()
                                                .fill(SIPLPalette.accent.opacity(0.72))
                                                .frame(height: 2)
                                        }
                                        .transition(.scale(scale: 0.985, anchor: .top).combined(with: .opacity))
                                }
                            }
                            if model.calls.isEmpty {
                                Text("История звонков пока пуста")
                                    .font(SIPLFont.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, minHeight: 120)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    }

                    if keypadPresented {
                        CompactDialPadOverlay(call: model.call, isPresented: $keypadPresented)
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .padding(.top, CallPanelView.idleHeight + 6)
                    }

                    if quickDialPresented {
                        QuickDialPanel(isPresented: $quickDialPresented)
                            .padding(.top, 6)
                            .padding(.trailing, 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                            .zIndex(5)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: quickDialPresented)
            }
        }
        .overlay(alignment: .top) {
            if model.systemMessagesPresented {
                GeometryReader { proxy in
                    let topInset: CGFloat = isCallIdle && model.pendingDial == nil ? 76 : 0
                    SystemMessagesPanel()
                        .frame(width: proxy.size.width, height: max(0, proxy.size.height - topInset))
                        .offset(y: topInset)
                }
                .zIndex(10)
            }
        }
    }

    private var isCallIdle: Bool {
        if case .idle = model.call.phase { return true }
        return false
    }

    private var bottomNavigation: some View {
        HStack(spacing: 0) {
            BottomNavButton(title: "ЗВОНКИ", symbol: "phone.fill", selected: model.section == .calls) {
                model.section = .calls
            }
            BottomNavButton(title: "ИСТОРИЯ", symbol: "clock.fill", selected: model.section == .history) {
                model.section = .history
            }
            BottomNavButton(title: "НАСТРОЙКИ", symbol: "gearshape.fill", selected: model.section == .settings) {
                model.section = .settings
            }
        }
        .frame(height: 58)
        .overlay(alignment: .top) { Divider().opacity(0.8) }
    }
}

private struct BottomNavButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(SIPLFont.system(size: 16, weight: .bold))
                Text(title).font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(selected ? SIPLPalette.accent : .primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(selected ? SIPLPalette.ink : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(SIPLHoverButtonStyle())
        .overlay(alignment: .trailing) { Divider().opacity(0.6) }
    }
}

struct ReferenceCallRow: View {
    @EnvironmentObject private var model: AppModel
    let call: CallRecord
    @State private var isHovered = false

    init(call: CallRecord) { self.call = call }

    private var contact: Contact? {
        model.contacts.first {
            $0.id == call.contactID || $0.normalizedPhone == normalizePhone(call.phone)
        }
    }

    private var isSelected: Bool { model.selectedCallID == call.id }

    var body: some View {
        GeometryReader { proxy in
            let hasReminder = model.reminder(for: call.contactID) != nil
            let trailingWidth: CGFloat = hasReminder ? 126 : 108
            let numberAreaWidth = max(0, proxy.size.width - trailingWidth)

            HStack(spacing: 0) {
                VStack(spacing: 4) {
                    if phoneLabel(call.phone) != nil {
                        PhoneLineLabel(phone: call.phone, color: isSelected ? .white : SIPLPalette.accentDeep)
                    }
                    DelayedPhoneRowNumber(
                        text: displayPhoneNumber(call.phone),
                        font: SIPLFont.nsFont(ofSize: 20, weight: .semibold),
                        textColor: isSelected ? .white : .labelColor,
                        onSingleClick: selectNumber,
                        onDoubleClick: callNumber
                    )
                    .frame(maxWidth: .infinity, minHeight: 29, maxHeight: 29, alignment: .center)

                    if let note = contact?.note, !note.isEmpty {
                        Text(note)
                            .font(SIPLFont.system(size: 11, weight: .medium))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.68) : .secondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: numberAreaWidth, height: proxy.size.height, alignment: .center)

                HStack(spacing: 6) {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(call.startedAt.callListDate)
                        Text(call.durationText)
                    }
                    .font(SIPLFont.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.72) : .secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)

                    if hasReminder {
                        Image(systemName: "bell.fill")
                            .font(SIPLFont.system(size: 10, weight: .bold))
                            .foregroundStyle(SIPLPalette.accentDeep)
                    }

                    CallHistoryDirectionIcon(call: call)
                }
                .padding(.trailing, 12)
                .frame(width: trailingWidth, height: proxy.size.height, alignment: .trailing)
            }
        }
        .frame(height: (contact?.note.isEmpty == false ? 72 : 52) + (phoneLabel(call.phone) != nil ? 16 : 0))
        .contentShape(Rectangle())
        .background(isSelected ? SIPLPalette.ink : Color.clear)
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .overlay {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
                .allowsHitTesting(false)
        }
        .onHover { isHovered = $0 }
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }

    private func selectNumber() {
        withAnimation(.easeOut(duration: 0.12)) {
            model.select(call)
        }
    }

    private func callNumber() {
        model.callNumber(call.phone, suggestedName: call.displayName)
    }
}
