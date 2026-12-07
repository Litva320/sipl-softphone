import SwiftUI

struct CallPanelView: View {
    static let idleHeight: CGFloat = 190

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var call: CallCoordinator
    @Binding var keypadPresented: Bool
    @Binding var quickDialPresented: Bool

    var body: some View {
        VStack(spacing: 0) {
            hero
                .frame(height: model.pendingDial == nil ? 76 : 112)
            informationRow
                .frame(height: 50)
            if model.pendingDial != nil {
                pendingControls
                    .frame(height: 64)
            } else {
                controls
                    .frame(height: 64)
            }
        }
        .overlay(
            Rectangle().stroke(
                Color.black.opacity(colorScheme == .dark ? 0.85 : 0.3),
                lineWidth: 1
            )
        )
    }

    private var hero: some View {
        ZStack(alignment: .leading) {
            SIPLPalette.ink
            if case .idle = call.phase, model.pendingDial == nil {
                Button(action: model.toggleSystemMessages) {
                    messagePreview
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
                .accessibilityLabel(model.systemMessagesPresented ? "Закрыть сообщения" : "Открыть все сообщения")
            } else {
                heroContent
                    .padding(.horizontal, 18)
            }
        }
        .overlay(alignment: .bottom) { Divider().opacity(0.75) }
    }

    private var messagePreview: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("СООБЩЕНИЯ")
                    .font(SIPLFont.system(size: 9, weight: .black, design: .monospaced))
                    .foregroundStyle(SIPLPalette.accent)
                if model.unreadSystemMessageCount > 0 {
                    Text("\(model.unreadSystemMessageCount) НОВЫХ")
                        .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(SIPLPalette.ink)
                        .padding(.horizontal, 5)
                        .background(SIPLPalette.accent)
                }
                Spacer(minLength: 0)
                if let message = model.systemMessages.first {
                    Text(message.receivedAt.formatted(date: .omitted, time: .shortened))
                        .font(SIPLFont.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                Text(model.systemMessagesPresented ? "СВЕРНУТЬ  ⌃" : "ВСЕ  ›")
                    .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
            if let message = model.systemMessages.first {
                Text("\(message.sender): \(message.body)")
                    .font(SIPLFont.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Сообщений пока нет")
                    .font(SIPLFont.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.65))
            }
        }
        .padding(.horizontal, 18)
    }

    @ViewBuilder
    private var heroContent: some View {
        switch call.phase {
        case .idle:
            if let pendingDial = model.pendingDial {
                VStack(alignment: .leading, spacing: 7) {
                    Text("ИСХОДЯЩИЙ В ОЧЕРЕДИ").referenceKicker(color: SIPLPalette.warning)
                    Text(displayPhoneNumber(pendingDial.phone))
                        .font(SIPLFont.system(size: 18, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .textSelection(.enabled)
                    Text("Начнётся после подключения линии")
                        .font(SIPLFont.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
            }
        case let .incoming(contact):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ВХОДЯЩИЙ ЗВОНОК").referenceKicker(color: SIPLPalette.accent)
                    Text(contact.displayName.uppercased())
                            .font(SIPLFont.system(size: 17, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(displayPhoneNumber(contact.phone))
                            .font(SIPLFont.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .textSelection(.enabled)
                        PhoneLineLabel(phone: contact.phone)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                ReferenceWaveform(
                    isMuted: false,
                    level: call.audioLevel,
                    transmitSpectrum: call.transmitSpectrum,
                    receiveSpectrum: call.receiveSpectrum,
                    mode: .ringing
                )
                .frame(maxWidth: 150)
                .frame(height: 48)
            }
        case let .dialing(contact, _):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ДОЗВОН · \(max(0, Int(settings.outgoingTimeout - call.dialingElapsed))) СЕК")
                        .referenceKicker(color: SIPLPalette.warning)
                    Text(contact.displayName.uppercased())
                            .font(SIPLFont.system(size: 17, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(displayPhoneNumber(contact.phone))
                            .font(SIPLFont.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .textSelection(.enabled)
                        PhoneLineLabel(phone: contact.phone)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                ReferenceWaveform(
                    isMuted: false,
                    level: call.audioLevel,
                    transmitSpectrum: call.transmitSpectrum,
                    receiveSpectrum: call.receiveSpectrum,
                    mode: .dialing
                )
                .frame(maxWidth: 150)
                .frame(height: 48)
            }
        case let .connected(contact, _):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(call.isMuted ? "МИКРОФОН ВЫКЛЮЧЕН" : "РАЗГОВОР")
                        .referenceKicker(color: call.isMuted ? SIPLPalette.warning : SIPLPalette.accent)
                    Spacer()
                    Text(duration(call.elapsed))
                        .font(SIPLFont.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                }
                Text(contact.displayName)
                    .font(SIPLFont.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                ReferenceWaveform(
                    isMuted: call.isMuted,
                    level: call.audioLevel,
                    transmitSpectrum: call.transmitSpectrum,
                    receiveSpectrum: call.receiveSpectrum
                )
                    .frame(height: 48)
            }
        }
    }

    @ViewBuilder
    private var informationRow: some View {
        switch call.phase {
        case .idle:
            if model.pendingDial != nil {
                HStack {
                    Text("ОЖИДАЕМ ПОДКЛЮЧЕНИЯ")
                        .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(SIPLPalette.warning)
                    Spacer()
                    Button { model.cancelPendingDial() } label: {
                        Text("ОТМЕНИТЬ")
                            .frame(width: 96)
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(SIPLHoverButtonStyle())
                        .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundStyle(SIPLPalette.danger)
                }
                .padding(.horizontal, 18)
            } else {
                HStack {
                    TextField("Введите номер или SIP", text: $call.dialText)
                        .textFieldStyle(.plain)
                        .font(SIPLFont.custom(size: 19))
                        .onSubmit { startCall() }
                    Button {
                        guard !call.dialText.isEmpty else { return }
                        call.dialText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(SIPLFont.system(size: 15, weight: .bold))
                            .foregroundStyle(call.dialText.isEmpty ? Color.secondary.opacity(0.25) : .secondary)
                            .frame(width: 30, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SIPLHoverButtonStyle())
                    .accessibilityLabel("Очистить номер")
                }
                .padding(.horizontal, 18)
            }
        case let .incoming(contact):
            HStack(spacing: 10) {
                Image(systemName: "note.text")
                Text(contact.note.isEmpty ? "Заметок об абоненте пока нет" : contact.note)
                    .font(SIPLFont.system(size: 11, weight: .medium))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
                Button { call.rejectIncoming() } label: {
                    Image(systemName: "phone.down.fill")
                        .font(SIPLFont.system(size: 21, weight: .black))
                        .frame(width: 48, height: 50)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
                .foregroundStyle(SIPLPalette.ink)
                .background(SIPLPalette.dangerDeep)
                .accessibilityLabel("Отклонить звонок")
                .overlay(alignment: .leading) { Divider() }
            }
            .padding(.leading, 18)
        case .dialing:
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Color.clear
                    Rectangle()
                        .fill(SIPLPalette.accent.opacity(0.25))
                        .frame(width: geometry.size.width * min(call.dialingElapsed / settings.outgoingTimeout, 1))
                    HStack {
                        Text("ОЖИДАЕМ ОТВЕТА")
                        Spacer()
                        Text("ЛИМИТ \(Int(settings.outgoingTimeout)) СЕК")
                    }
                    .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 18)
                }
            }
        case .connected:
            HStack(spacing: 12) {
                SignalBars(quality: call.connectionQuality)
                Text("СВЯЗЬ: \(call.connectionQuality.title.uppercased())")
                    .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                Spacer()
                Text(call.isMuted ? "ВАС НЕ СЛЫШНО" : "МИКРОФОН АКТИВЕН")
                    .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(call.isMuted ? SIPLPalette.danger : SIPLPalette.accentDeep)
            }
            .padding(.horizontal, 18)
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            ReferenceControl(title: "БЫСТРЫЙ НАБОР", symbol: "phone.badge.plus", active: quickDialPresented) {
                quickDialPresented.toggle()
                keypadPresented = false
            }
            ReferenceControl(title: "КЛАВИШИ", symbol: "circle.grid.3x3.fill", active: keypadPresented) {
                keypadPresented = true
            }
            ReferenceControl(title: "АВТО", symbol: settings.autoAnswerEnabled ? "bolt.fill" : "bolt", active: settings.autoAnswerEnabled) {
                settings.autoAnswerEnabled.toggle()
            }
        }
        .overlay(alignment: .top) { Divider().opacity(0.75) }
    }

    private var pendingControls: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(SIPLFont.system(size: 19, weight: .bold))
                .foregroundStyle(SIPLPalette.warning)
            VStack(alignment: .leading, spacing: 3) {
                Text("ПОДКЛЮЧАЕМ ЛИНИЮ")
                    .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                Text(model.lineStatusDetail.isEmpty ? model.lineStatus.lineTitle : model.lineStatusDetail)
                    .font(SIPLFont.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .overlay(alignment: .top) { Divider().opacity(0.75) }
    }

    private func startCall() {
        guard dialablePhone(call.dialText) != nil else { return }
        model.callNumber(call.dialText)
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

struct CompactDialPadOverlay: View {
    @ObservedObject var call: CallCoordinator
    @Binding var isPresented: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("КЛАВИШИ")
                    .referenceKicker(color: SIPLPalette.accent)
                Spacer()
                Button {
                    isPresented = false
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "xmark")
                        Text("ЗАКРЫТЬ")
                    }
                    .font(SIPLFont.system(size: 9, weight: .black, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 88, height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
                .accessibilityLabel("Закрыть клавиши")
            }
            .padding(.horizontal, 15)
            .frame(height: 42)
            .overlay(alignment: .bottom) { Divider().opacity(0.65) }

            ReferenceDialPad { digit in
                if case .connected = call.phase { call.sendDTMF(digit) }
                else { call.appendDialDigit(digit) }
            }
        }
        .frame(maxWidth: 332)
        .background(SIPLPalette.ink)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.30), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
        .accessibilityElement(children: .contain)
    }
}

private struct ReferenceControl: View {
    let title: String
    let symbol: String
    let active: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(SIPLFont.system(size: 19, weight: .bold))
                Text(title)
                    .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(active ? SIPLPalette.accentDeep : .primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(SIPLHoverButtonStyle())
        .overlay(alignment: .trailing) { Divider().opacity(0.7) }
    }
}

struct ReferenceDialPad: View {
    let onDigit: (String) -> Void
    private let digits: [(number: String, letters: String)] = [
        ("1", ""), ("2", "ABC"), ("3", "DEF"),
        ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
        ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"),
        ("*", ""), ("0", "+"), ("#", "")
    ]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 3)
    var body: some View {
        LazyVGrid(columns: columns, spacing: 0) {
            ForEach(digits, id: \.number) { digit in
                Button { onDigit(digit.number) } label: {
                    VStack(spacing: 1) {
                        Text(digit.number)
                            .font(SIPLFont.system(size: 23, weight: .black, design: .monospaced))
                        Text(digit.letters)
                            .font(SIPLFont.system(size: 7, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
                .overlay(Rectangle().stroke(Color.primary.opacity(0.18), lineWidth: 0.5))
            }
        }
    }
}

private struct ReferenceWaveform: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isMuted: Bool
    let level: Double
    let transmitSpectrum: [Double]
    let receiveSpectrum: [Double]
    var mode: FlowWaveMode = .live

    var body: some View {
        FlowWaveVisualizer(
            isMuted: isMuted,
            transmitLevel: level,
            receiveLevel: 0,
            transmitSpectrum: transmitSpectrum,
            receiveSpectrum: receiveSpectrum,
            compact: true,
            reduceMotion: reduceMotion,
            mode: mode
        )
    }
}

private struct SignalBars: View {
    let quality: ConnectionQuality
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { index in
                Rectangle()
                    .fill(index <= quality.rawValue ? SIPLPalette.accentDeep : Color.secondary.opacity(0.22))
                    .frame(width: 3, height: CGFloat(4 + index * 3))
            }
        }
    }
}

private extension View {
    func referenceKicker(color: Color = Color.white.opacity(0.56)) -> some View {
        self.font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(0.5)
            .foregroundStyle(color)
    }
}
