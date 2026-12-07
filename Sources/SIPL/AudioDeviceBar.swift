import AppKit
import SwiftUI

struct AudioDeviceBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var audioDevices: AudioDeviceManager

    var body: some View {
        HStack(spacing: 0) {
            AudioDeviceMenu(
                title: "Микрофон",
                symbol: "mic.fill",
                selection: Binding(
                    get: { settings.selectedInputDevice },
                    set: { settings.selectedInputDevice = $0; model.applyAudioSettings() }
                ),
                devices: audioDevices.inputDevices,
                systemName: audioDevices.systemInputName,
                refresh: audioDevices.refresh
            )
            Divider().opacity(0.55)
            AudioDeviceMenu(
                title: "Динамики",
                symbol: "speaker.wave.2.fill",
                selection: Binding(
                    get: { settings.selectedOutputDevice },
                    set: { settings.selectedOutputDevice = $0; model.applyAudioSettings() }
                ),
                devices: audioDevices.outputDevices,
                systemName: audioDevices.systemOutputName,
                refresh: audioDevices.refresh
            )
        }
        .frame(height: 52)
        .background(Color.primary.opacity(0.025))
        .overlay(alignment: .bottom) { Divider().opacity(0.7) }
        .onAppear { audioDevices.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            audioDevices.refresh()
        }
    }
}

/// Кнопка-источник: всегда показывает, что выбрано сейчас, по нажатию —
/// список устройств. Обычный Menu здесь не годится: в стиле borderlessButton
/// macOS выбрасывает вложенную вёрстку подписи и оставляет одно слово.
private struct AudioDeviceMenu: View {
    let title: String
    let symbol: String
    @Binding var selection: String
    let devices: [AudioDeviceInfo]
    let systemName: String?
    let refresh: () -> Void

    @State private var listPresented = false
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    private var iconColor: Color {
        if unavailable { return SIPLPalette.warning }
        return colorScheme == .dark ? SIPLPalette.accent : SIPLPalette.accentDeep
    }

    private var selectedDevice: AudioDeviceInfo? {
        devices.first { matchesSelection($0) }
    }

    private var followsSystem: Bool { selection == "system" }
    private var unavailable: Bool { !followsSystem && selectedDevice == nil }

    private var selectedName: String {
        if followsSystem { return systemName ?? "Как в системе" }
        return selectedDevice?.name ?? "Устройство отключено"
    }

    var body: some View {
        Button {
            refresh()
            listPresented.toggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: unavailable ? "exclamationmark.triangle.fill" : symbol)
                    .font(SIPLFont.system(size: 12, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(iconColor.opacity(0.13))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(title.uppercased())
                            .font(SIPLFont.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if followsSystem {
                            Text("АВТО")
                                .font(SIPLFont.system(size: 7, weight: .black, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 3)
                                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.secondary.opacity(0.5), lineWidth: 0.5))
                        }
                    }
                    Text(selectedName)
                        .font(SIPLFont.system(size: 12, weight: .semibold))
                        .foregroundStyle(unavailable ? SIPLPalette.warning : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.up.chevron.down")
                    .font(SIPLFont.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(listPresented ? 0.08 : isHovered ? 0.05 : 0))
            )
            .padding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .popover(isPresented: $listPresented, arrowEdge: .bottom) { deviceList }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .help("\(title): \(selectedName)")
        .accessibilityLabel(title)
        .accessibilityValue(selectedName)
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

            row(name: "Как в системе", detail: systemName, selected: followsSystem) { choose("system") }

            if !devices.isEmpty {
                Divider().padding(.vertical, 4)
                ForEach(devices) { device in
                    row(name: device.name, detail: nil, selected: matchesSelection(device)) { choose(device.stringID) }
                }
            }
            if unavailable {
                Divider().padding(.vertical, 4)
                row(name: selection, detail: "Не подключено", selected: true, warning: true) {}
            }
        }
        .padding(8)
        .frame(width: 280)
    }

    private func row(name: String, detail: String?, selected: Bool, warning: Bool = false,
                     action: @escaping () -> Void) -> some View {
        DeviceRow(name: name, detail: detail, selected: selected, warning: warning) {
            action()
            listPresented = false
        }
    }

    private func matchesSelection(_ device: AudioDeviceInfo) -> Bool {
        device.uid == selection || String(device.id) == selection || device.name == selection
    }

    private func choose(_ value: String) {
        guard value != selection,
              !(value != "system" && devices.contains { $0.stringID == value && matchesSelection($0) })
        else { return }
        selection = value
    }
}

private struct DeviceRow: View {
    let name: String
    let detail: String?
    let selected: Bool
    let warning: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(SIPLFont.system(size: 10, weight: .bold))
                    .foregroundStyle(warning ? SIPLPalette.warning : SIPLPalette.accentDeep)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(SIPLFont.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(warning ? SIPLPalette.warning : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let detail {
                        Text(detail)
                            .font(SIPLFont.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.07 : selected ? 0.035 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
