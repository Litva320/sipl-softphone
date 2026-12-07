import SwiftUI

struct SystemMessagesPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @State private var visibleCount = 100

    private var surface: Color {
        scheme == .dark ? Color(red: 0.055, green: 0.058, blue: 0.06) : Color(red: 0.965, green: 0.955, blue: 0.925)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("СООБЩЕНИЯ")
                        .font(SIPLFont.system(size: 16, weight: .black, design: .monospaced))
                    Text("АТС и служебные события · без звука")
                        .font(SIPLFont.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: model.closeSystemMessages) {
                    Image(systemName: "xmark")
                        .font(SIPLFont.system(size: 15, weight: .black))
                        .frame(width: 34, height: 34)
                        .overlay(Rectangle().stroke(SIPLPalette.accentDeep.opacity(0.55), lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
                .accessibilityLabel("Закрыть сообщения")
            }
            .padding(.horizontal, 18)
            .frame(height: 66)
            .overlay(alignment: .bottom) { Divider().opacity(0.75) }

            if model.systemMessages.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "message")
                        .font(SIPLFont.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Сообщений пока нет")
                        .font(SIPLFont.system(size: 13, weight: .bold))
                    Text("Здесь появятся сообщения от АТС")
                        .font(SIPLFont.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.systemMessages.prefix(visibleCount)) { message in
                            SystemMessageRow(message: message)
                        }
                        if model.systemMessages.count > visibleCount {
                            Button("ПОКАЗАТЬ ЕЩЁ") {
                                visibleCount += 100
                            }
                            .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .buttonStyle(SIPLHoverButtonStyle())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: 480, maxHeight: 510)
        .background(surface)
        .overlay(Rectangle().stroke(SIPLPalette.accentDeep.opacity(scheme == .dark ? 0.7 : 0.55), lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
        .padding(14)
    }
}

private struct SystemMessageRow: View {
    let message: SystemMessage

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(message.receivedAt.formatted(date: .omitted, time: .shortened))
                .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(message.sender.uppercased())
                    .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(SIPLPalette.accentDeep)
                Text(message.body)
                    .font(SIPLFont.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }
}
