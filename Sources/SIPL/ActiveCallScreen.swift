import SwiftUI

struct ActiveCallScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var call: CallCoordinator
    @FocusState private var noteEditorFocused: Bool

    private var contact: Contact? { call.phase.contact }

    var body: some View {
        GeometryReader { geometry in
            let controlHeight: CGFloat = isConnected ? 58 : 42
            let deficit = max(0, 184 + 68 + 100 + controlHeight + 68 - geometry.size.height)
            let historyHeight = max(0, 100 - deficit)
            let heroHeight = 184 - min(38, max(0, deficit - 100))
            let noteHeight = 68 - min(20, max(0, deficit - 138))

            VStack(spacing: 0) {
                hero(compact: heroHeight < 184)
                    .frame(height: heroHeight)
                noteArea
                    .frame(height: noteHeight)
                if historyHeight >= 68 {
                    callHistory
                        .frame(height: historyHeight)
                        .clipped()
                }
                controls
                    .frame(height: controlHeight)
                primaryActions
                    .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { selectCurrentContact() }
        .onChange(of: call.phase) { _, _ in selectCurrentContact() }
        .onDisappear { call.noteEditorFocused = false }
    }

    private func hero(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack {
                HStack(spacing: 7) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusTitle)
                }
                Spacer()
                Text(rightStatus)
            }
            .font(SIPLFont.custom(size: 9))
            .foregroundStyle(statusColor)

            if let phone = contact?.phone, phoneLabel(phone) != nil {
                PhoneLineLabel(phone: phone)
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            SelectablePhoneNumber(
                text: displayPhoneNumber(contact?.phone ?? "—"),
                font: SIPLFont.nsFont(ofSize: 27, weight: .bold),
                textColor: .white,
                alignment: .center
            )
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 32, alignment: .center)

            if let note = contact?.note, !note.isEmpty {
                Text(note)
                    .font(SIPLFont.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Один и тот же экземпляр волны на входящем, дозвоне и разговоре:
            // при ответе она плавно перетекает в живой звук без пересоздания.
            switch call.phase {
            case .incoming, .dialing, .connected:
                FlowWaveVisualizer(
                    isMuted: call.isMuted,
                    transmitLevel: call.transmitAudioLevel,
                    receiveLevel: call.receiveAudioLevel,
                    transmitSpectrum: call.transmitSpectrum,
                    receiveSpectrum: call.receiveSpectrum,
                    compact: false,
                    reduceMotion: reduceMotion,
                    mode: waveMode
                )
                .frame(height: compact ? 46 : 57)
            default:
                Spacer(minLength: 0)
                HStack(spacing: 7) {
                    ForEach(0..<8, id: \.self) { index in
                        Circle()
                            .fill(statusColor.opacity(0.25 + Double(index) * 0.08))
                            .frame(width: 6, height: 6)
                    }
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, compact ? 12 : 18)
        .background(SIPLPalette.ink)
    }

    private var noteArea: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text("ЗАМЕТКА К АБОНЕНТУ")
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                Spacer()
                Text("АВТОСОХР.")
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
            .font(SIPLFont.system(size: 7, weight: .bold, design: .monospaced))
            .foregroundStyle(.secondary)
            TextEditor(text: noteBinding)
                .font(SIPLFont.system(size: 10, weight: .medium))
                .scrollContentBackground(.hidden)
                .focused($noteEditorFocused)
                .onChange(of: noteEditorFocused) { _, isFocused in
                    call.noteEditorFocused = isFocused
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider().opacity(0.7) }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if isConnected {
                controlButtons
                    .frame(height: 34)
            } else {
                controlButtons
                    .frame(maxHeight: .infinity)
            }

            if isConnected {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { call.diagnosticsExpanded.toggle() }
                } label: {
                    HStack {
                        ConnectionBars(quality: call.connectionQuality)
                        Text(call.diagnosticsExpanded ? call.diagnostics.summary.uppercased() : "СВЯЗЬ: \(call.connectionQuality.title.uppercased())")
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        Spacer()
                        Image(systemName: call.diagnosticsExpanded ? "chevron.up" : "chevron.down")
                    }
                    .font(SIPLFont.system(size: 8, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
                .frame(height: 24)
                .overlay(alignment: .top) { Divider().opacity(0.6) }
            }
        }
        .overlay(alignment: .bottom) { Divider().opacity(0.7) }
    }

    private var controlButtons: some View {
        HStack(spacing: 6) {
            ActiveControl(
                title: call.isMuted ? "МИКРОФОН ВКЛ." : "MUTE",
                symbol: call.isMuted ? "mic.fill" : "mic.slash.fill",
                active: call.isMuted,
                enabled: isConnected
            ) { call.toggleMute() }
            .frame(width: 84)

            if isIncoming {
                ActiveControl(
                    title: call.isRingtoneMuted ? "ЗВУК ВКЛ." : "ТИХО",
                    symbol: call.isRingtoneMuted ? "speaker.wave.2.fill" : "bell.slash.fill",
                    active: call.isRingtoneMuted,
                    enabled: true
                ) { call.toggleRingtoneMute() }
                .frame(width: 84)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }

    private var callHistory: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("ПРОШЛЫЕ ЗВОНКИ")
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                Spacer(minLength: 4)
                Text("\(previousCalls.count)")
            }
            .font(SIPLFont.system(size: 8, weight: .bold, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(height: 25, alignment: .leading)
            .overlay(alignment: .bottom) { Divider().opacity(0.55) }

            if previousCalls.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(SIPLFont.system(size: 15, weight: .medium))
                    Text("ПОКА НЕТ ЗВОНКОВ")
                        .font(SIPLFont.system(size: 7, weight: .bold, design: .monospaced))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(previousCalls.prefix(4))) { item in
                            compactHistoryRow(item)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.035))
        .overlay(alignment: .top) { Divider().opacity(0.55) }
    }

    private func compactHistoryRow(_ item: CallRecord) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.direction == .incoming ? "arrow.down.left" : "arrow.up.right")
                .font(SIPLFont.system(size: 11, weight: .black))
                .foregroundStyle(historyColor(for: item))
                .frame(width: 13)

            VStack(alignment: .leading, spacing: 1) {
                Text("\(item.direction.title.uppercased()) · \(item.result.title.uppercased())")
                    .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text(historyDate(item.startedAt))
                    .font(SIPLFont.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(item.durationText)
                .font(SIPLFont.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, minHeight: 29, maxHeight: 29, alignment: .leading)
        .overlay(alignment: .bottom) { Divider().opacity(0.35) }
    }

    private var previousCalls: [CallRecord] {
        guard let contact else { return [] }
        return model.calls
            .filter { normalizePhone($0.phone) == contact.normalizedPhone }
            .sorted { $0.startedAt > $1.startedAt }
    }

    private func historyDate(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    private func historyColor(for item: CallRecord) -> Color {
        let unsuccessful: [CallResult] = [.missed, .noAnswer, .rejected, .cancelled, .failed]
        if unsuccessful.contains(item.result) {
            return item.direction == .incoming ? SIPLPalette.historyMissed : SIPLPalette.orange
        }
        return item.direction == .incoming ? SIPLPalette.success : SIPLPalette.teal
    }

    @ViewBuilder
    private var primaryActions: some View {
        switch call.phase {
        case .incoming:
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ActionButton(
                        title: "ПРИНЯТЬ",
                        symbol: "phone.fill",
                        color: SIPLPalette.accent,
                        foreground: SIPLPalette.ink,
                        iconSize: 48,
                        iconOnly: true
                    ) {
                        call.acceptIncoming()
                    }
                    .frame(width: proxy.size.width * 0.70)

                    ActionButton(
                        title: "ОТКЛОНИТЬ",
                        symbol: "phone.down.fill",
                        color: SIPLPalette.dangerDeep,
                        foreground: SIPLPalette.ink,
                        iconSize: 35,
                        iconOnly: true
                    ) {
                        call.rejectIncoming()
                    }
                    .frame(width: proxy.size.width * 0.30)
                }
            }
        case .dialing:
            ActionButton(
                title: "ОТМЕНИТЬ ВЫЗОВ",
                symbol: "phone.down.fill",
                color: SIPLPalette.dangerDeep,
                foreground: SIPLPalette.ink,
                iconSize: 51,
                iconOnly: true
            ) {
                call.cancelOrHangup()
            }
        case .connected:
            ActionButton(
                title: "ЗАВЕРШИТЬ",
                symbol: "phone.down.fill",
                color: SIPLPalette.dangerDeep,
                foreground: SIPLPalette.ink,
                iconSize: 51,
                iconOnly: true
            ) {
                call.cancelOrHangup()
            }
        case .idle:
            EmptyView()
        }
    }

    private var noteBinding: Binding<String> {
        Binding(
            get: { model.selectedContact?.note ?? contact?.note ?? "" },
            set: { model.updateSelectedContact(note: $0) }
        )
    }

    private var waveMode: FlowWaveMode {
        switch call.phase {
        case .incoming: .ringing
        case .dialing: .dialing
        default: .live
        }
    }

    private var isConnected: Bool {
        if case .connected = call.phase { return true }
        return false
    }

    private var isIncoming: Bool {
        if case .incoming = call.phase { return true }
        return false
    }

    private var statusTitle: String {
        switch call.phase {
        case .incoming: "ВХОДЯЩИЙ ЗВОНОК"
        case .dialing: "ДОЗВОН · ОЖИДАНИЕ ОТВЕТА"
        case .connected: "АБОНЕНТ ОТВЕТИЛ"
        case .idle: "ГОТОВ"
        }
    }

    private var rightStatus: String {
        switch call.phase {
        case .dialing: "ОСТАЛОСЬ \(max(0, Int(settings.outgoingTimeout - call.dialingElapsed))) С"
        case .connected: formatDuration(call.elapsed)
        default: ""
        }
    }

    private var statusColor: Color {
        switch call.phase {
        case .dialing: SIPLPalette.warning
        default: SIPLPalette.accent
        }
    }

    private func selectCurrentContact() {
        guard let contact else { return }
        model.reload()
        model.selectedContactID = contact.id
    }

    private func formatDuration(_ value: TimeInterval) -> String {
        let seconds = max(0, Int(value))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct ActiveControl: View {
    let title: String
    let symbol: String
    let active: Bool
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        Button {
            guard enabled else { return }
            action()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(SIPLFont.system(size: 14, weight: .bold))
                Text(title)
                    .font(SIPLFont.system(size: 6.5, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
            }
            .foregroundStyle(active ? SIPLPalette.accentDeep : .primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(SIPLHoverButtonStyle())
        .opacity(enabled ? 1 : 0.32)
        .overlay(alignment: .trailing) { Divider().opacity(0.65) }
    }
}

private struct ActionButton: View {
    let title: String
    let symbol: String
    let color: Color
    let foreground: Color
    var iconSize: CGFloat = 17
    var textSize: CGFloat = 11
    var spacing: CGFloat = 10
    var iconOnly = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group {
                if iconOnly {
                    Image(systemName: symbol)
                        .font(SIPLFont.system(size: iconSize, weight: .black))
                } else {
                    HStack(spacing: spacing) {
                        Image(systemName: symbol).font(SIPLFont.system(size: iconSize, weight: .black))
                        Text(title).font(SIPLFont.custom(size: textSize))
                    }
                }
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color)
            .contentShape(Rectangle())
        }
        .buttonStyle(SIPLHoverButtonStyle())
        .accessibilityLabel(title)
    }
}

private struct ConnectionBars: View {
    let quality: ConnectionQuality
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { index in
                Rectangle()
                    .fill(index <= quality.rawValue ? SIPLPalette.accentDeep : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(4 + index * 3))
            }
        }
    }
}
