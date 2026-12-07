import SwiftUI

private enum CompactSettingsPage: String, CaseIterable, Identifiable {
    case calls = "ЗВОНКИ"
    case audio = "ЗВУК"
    case sip = "SIP"
    case appearance = "ВИД"
    var id: String { rawValue }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var audioDevices: AudioDeviceManager
    @State private var page: CompactSettingsPage = .calls
    @State private var validationMessage = ""

    init(audioDevices: AudioDeviceManager) {
        _audioDevices = ObservedObject(wrappedValue: audioDevices)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(CompactSettingsPage.allCases) { item in
                    Button { page = item } label: {
                        Text(item.rawValue)
                            .font(SIPLFont.system(size: 14, weight: .black, design: .monospaced))
                            .foregroundStyle(page == item ? SIPLPalette.ink : .secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(page == item ? SIPLPalette.accent : Color.clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SIPLHoverButtonStyle())
                    .overlay(alignment: .trailing) { Divider().opacity(0.55) }
                }
            }
            .frame(height: 42)
            .overlay(alignment: .bottom) { Divider().opacity(0.75) }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch page {
                    case .calls: callsPage
                    case .audio: audioPage
                    case .sip: sipPage
                    case .appearance: appearancePage
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var callsPage: some View {
        VStack(spacing: 0) {
            SettingSection(title: "ВХОДЯЩИЕ ЗВОНКИ") {
                SettingsToggle(isOn: $settings.incomingNotificationsEnabled, title: "Уведомление о входящем", subtitle: "Показывать имя и номер звонящего в macOS")
                .onChange(of: settings.incomingNotificationsEnabled) { _, enabled in
                    model.applyNotificationPreferences()
                }
                Divider()
                SettingsToggle(isOn: $settings.autoAnswerEnabled, title: "Автоприём", subtitle: "Поднимать трубку автоматически")
                Divider()
                HStack {
                    SettingDescription(title: "Задержка", subtitle: "Показать имя и заметку перед ответом")
                    Spacer()
                    Stepper("", value: $settings.autoAnswerDelay, in: 0...10, step: 0.5)
                        .labelsHidden()
                    Text("\(settings.autoAnswerDelay, specifier: "%.1f") С")
                        .font(SIPLFont.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(width: 45)
                }
                .disabled(!settings.autoAnswerEnabled)
                .opacity(settings.autoAnswerEnabled ? 1 : 0.45)
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "keyboard")
                        .font(SIPLFont.system(size: 16, weight: .bold))
                        .foregroundStyle(SIPLPalette.accentDeep)
                    SettingDescription(title: "Положить трубку", subtitle: "⌘⌥K работает даже когда SIPL в фоне")
                    Spacer()
                }
            }

            SettingSection(title: "УВЕДОМЛЕНИЯ SIPL") {
                SettingsToggle(isOn: $settings.callbackNotificationsEnabled, title: "Напоминания перезвонить", subtitle: "Показывать системное уведомление в нужное время")
                .onChange(of: settings.callbackNotificationsEnabled) { _, _ in
                    model.applyNotificationPreferences()
                }
                Divider()
                SettingsToggle(isOn: $settings.systemMessageNotificationsEnabled, title: "Сообщения от АТС", subtitle: "Показывать беззвучные уведомления macOS")
                .onChange(of: settings.systemMessageNotificationsEnabled) { _, _ in
                    model.applyNotificationPreferences()
                }
                Divider()
                SettingsToggle(isOn: $settings.notificationSoundsEnabled, title: "Звук напоминаний", subtitle: "Стандартный звук macOS для напоминаний перезвонить")
                .onChange(of: settings.notificationSoundsEnabled) { _, _ in
                    model.applyNotificationPreferences()
                }
            }

            SettingSection(title: "ИСХОДЯЩИЕ ЗВОНКИ") {
                HStack {
                    SettingDescription(title: "Время дозвона", subtitle: "После этого вызов завершится")
                    Spacer()
                    Text("\(Int(settings.outgoingTimeout)) СЕК")
                        .font(SIPLFont.system(size: 14, weight: .black, design: .monospaced))
                        .foregroundStyle(SIPLPalette.accentDeep)
                }
                Slider(value: $settings.outgoingTimeout, in: 5...120, step: 5)
                    .tint(SIPLPalette.accent)
            }

            SettingSection(title: "ССЫЛКИ TEL:") {
                SettingDescription(
                    title: model.telLinkHandler.isSIPLDefault ? "Телефонные ссылки открывает SIPL" : "Сейчас открывает: \(model.telLinkHandler.currentHandlerName)",
                    subtitle: "После включения SIPL будет запускаться при клике на tel:+380… даже если приложение закрыто"
                )
                Button(model.telLinkHandler.isSIPLDefault ? "ВЕРНУТЬ ПРЕЖНЕЕ ПРИЛОЖЕНИЕ" : "ОТКРЫВАТЬ TEL: В SIPL") {
                    if model.telLinkHandler.isSIPLDefault {
                        model.telLinkHandler.restorePreviousHandler()
                    } else {
                        model.telLinkHandler.makeSIPLDefault()
                    }
                }
                .referenceAction(accented: !model.telLinkHandler.isSIPLDefault)
                if let error = model.telLinkHandler.lastError {
                    Text(error)
                        .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(SIPLPalette.danger)
                }
            }

        }
        .onAppear { model.telLinkHandler.refresh() }
    }

    private var audioPage: some View {
        VStack(spacing: 0) {
            SettingSection(title: "ГРОМКОСТЬ ЗВОНКА") {
                VolumeSettingRow(
                    title: "Выход — наушники и динамики",
                    subtitle: "Громкость входящего голоса и звонка",
                    value: $settings.outputVolume
                )
                .onChange(of: settings.outputVolume) { _, _ in model.applyAudioVolumeSettings() }
                Divider()
                VolumeSettingRow(
                    title: "Вход — микрофон",
                    subtitle: "Громкость, с которой вас слышит абонент",
                    value: $settings.inputVolume
                )
                .onChange(of: settings.inputVolume) { _, _ in model.applyAudioVolumeSettings() }
            }

            SettingSection(title: "ЗВУКИ SIPL") {
                HStack {
                    SettingDescription(title: "Громкость мелодий", subtitle: "Сигналы SIPL и сообщения от АТС")
                    Spacer()
                    Text("\(Int(settings.callSoundVolume * 100))%")
                        .font(SIPLFont.system(size: 13, weight: .black, design: .monospaced))
                        .foregroundStyle(SIPLPalette.accentDeep)
                        .frame(width: 42, alignment: .trailing)
                }
                Slider(value: $settings.callSoundVolume, in: 0...1, step: 0.05)
                    .tint(SIPLPalette.accent)
                Divider()
                TonePicker(
                    title: "Входящий",
                    selection: $settings.incomingCallTone,
                    options: SIPLSound.options(builtIn: .incomingCalm),
                    preview: model.previewSound
                )
                Divider()
                TonePicker(
                    title: "Абонент ответил",
                    selection: $settings.answeredCallTone,
                    options: SIPLSound.options(builtIn: .answeredCalm),
                    preview: model.previewSound
                )
                Divider()
                TonePicker(
                    title: "Нет связи с сервером",
                    selection: $settings.disconnectCallTone,
                    options: SIPLSound.options(builtIn: .disconnectCalm),
                    preview: model.previewSound
                )
                Divider()
                HStack(alignment: .top, spacing: 10) {
                    Text("Свои мелодии: положите файлы .wav, .m4a, .mp3 или .aiff в папку — они появятся в списках выше.")
                        .font(SIPLFont.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("ОТКРЫТЬ ПАПКУ") { model.openCustomSoundsFolder() }
                        .referenceAction(accented: false)
                        .frame(width: 130)
                }
            }

            SettingSection(title: "СООБЩЕНИЯ ОТ АТС") {
                SettingsToggle(
                    isOn: $settings.systemMessageSoundEnabled,
                    title: "Звуковой сигнал",
                    subtitle: "Коротко сообщает о новом сообщении Asterisk"
                )
                if settings.systemMessageSoundEnabled {
                    TonePicker(
                        title: "Сигнал",
                        selection: $settings.systemMessageTone,
                        options: SIPLSound.options(builtIn: .systemMessage),
                        preview: model.previewSound
                    )
                }
            }

            SettingSection(title: "СИСТЕМНЫЙ ЗВУК") {
                Text("SIPL регулирует сам аудиосигнал. При включённой галочке во время звонка удерживается выбранная громкость устройства после переключения Bluetooth-профиля. Если выбрано «Как в системе», используются текущие устройства по умолчанию.")
                    .font(SIPLFont.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                SettingsToggle(
                    isOn: $settings.outputVolumeGuardEnabled,
                    title: "Блокирование громкости",
                    subtitle: "Удерживать выбранную громкость во время звонка и переключения Bluetooth-профиля"
                )
                .onChange(of: settings.outputVolumeGuardEnabled) { _, _ in
                    model.applyOutputVolumeGuardSettings()
                }
            }
            SettingSection(title: "РУЧНОЙ ВЫБОР") {
                CompactAudioPicker(title: "Микрофон", selection: $settings.selectedInputDevice, devices: audioDevices.inputDevices)
                    .id(audioDevices.refreshRevision)
                    .onChange(of: settings.selectedInputDevice) { _, _ in model.applyAudioSettings() }
                Divider()
                CompactAudioPicker(title: "Динамики", selection: $settings.selectedOutputDevice, devices: audioDevices.outputDevices)
                    .id(audioDevices.refreshRevision)
                    .onChange(of: settings.selectedOutputDevice) { _, _ in model.applyAudioSettings() }
                Button("ОБНОВИТЬ СПИСОК") { audioDevices.refresh() }
                    .referenceAction(accented: false)
                if model.microphoneAccessDenied {
                    Text("Нет доступа к микрофону. Разрешите SIPL в Системных настройках → Конфиденциальность → Микрофон.")
                        .font(SIPLFont.system(size: 10, weight: .bold))
                        .foregroundStyle(SIPLPalette.danger)
                }
            }
        }
    }

    private var sipPage: some View {
        VStack(spacing: 0) {
            SettingSection(title: "СОСТОЯНИЕ ЛИНИИ") {
                HStack(spacing: 10) {
                    Circle()
                        .fill(sipStatusColor)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.lineStatus.title)
                            .font(SIPLFont.system(size: 14, weight: .bold))
                        Text(model.lineStatusDetail.isEmpty ? model.lineStatus.lineTitle : model.lineStatusDetail)
                            .font(SIPLFont.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                }
            }

            SettingSection(title: "УЧЁТНАЯ ЗАПИСЬ SIP") {
                CompactField(title: "SIP-СЕРВЕР", placeholder: "sip.example.com", text: $settings.sipServer)
                CompactField(title: "ДОМЕН", placeholder: "Если отличается от сервера", text: $settings.sipDomain)
                HStack(spacing: 10) {
                    CompactField(title: "ПОРТ", placeholder: "5060", text: $settings.sipPort)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ТРАНСПОРТ").referenceFieldLabel()
                        Picker("", selection: $settings.transport) {
                            ForEach(SIPTransport.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                    }
                }
                CompactField(title: "ЛОГИН", placeholder: "1001", text: $settings.sipUsername)
                CompactField(title: "AUTHENTICATION ID", placeholder: "Если отличается", text: $settings.sipAuthID)
                CompactField(title: "ОТОБРАЖАЕМОЕ ИМЯ", placeholder: "Имя для абонентов", text: $settings.sipDisplayName)
                CompactField(title: "ПАРОЛЬ", placeholder: "Хранится в Keychain", text: $settings.sipPassword, secure: true)
            }

            SettingSection(title: "НАБОР НОМЕРА") {
                CompactField(title: "ПРЕФИКС", placeholder: "Например, +38", text: $settings.dialPrefix)
                Text("Добавляется к номерам от 7 цифр без кода страны: 050… → +38050…. Внутренние и служебные номера набираются как есть. Пусто — номера набираются без изменений.")
                    .font(SIPLFont.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingSection(title: "РАСШИРЕННЫЕ ПАРАМЕТРЫ") {
                Toggle("Показать дополнительные поля", isOn: $settings.showAdvancedSIP)
                    .toggleStyle(.switch)
                    .tint(SIPLPalette.accent)
                if settings.showAdvancedSIP {
                    CompactField(title: "ИСХОДЯЩИЙ PROXY", placeholder: "proxy.example.com", text: $settings.outboundProxy)
                    CompactField(title: "STUN", placeholder: "stun.example.com", text: $settings.stunServer)
                    Picker("DTMF", selection: $settings.dtmfMode) {
                        ForEach(DTMFMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Button("СОХРАНИТЬ И ПОДКЛЮЧИТЬ") { validateAndConnect() }
                    .referenceAction(accented: true)
                if !validationMessage.isEmpty {
                    Text(validationMessage)
                        .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(validationMessage.hasPrefix("ГОТОВО") ? SIPLPalette.accentDeep : SIPLPalette.danger)
                }
                Text("SIPL зарегистрируется на сервере и покажет точный ответ АТС.")
                    .font(SIPLFont.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var appearancePage: some View {
        VStack(spacing: 0) {
            SettingSection(title: "ОФОРМЛЕНИЕ") {
                Text("Тема меняется сразу и применяется ко всему SIPL.")
                    .font(SIPLFont.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(SIPLTheme.allCases) { theme in
                        ThemeOption(theme: theme, selected: settings.theme == theme) {
                            settings.theme = theme
                        }
                    }
                }
            }
            SettingSection(title: "ЗАПУСК") {
                SettingsToggle(isOn: $settings.launchAtLogin, title: "Запускать вместе с macOS", subtitle: "Чтобы принимать входящие после входа в систему")
            }
        }
    }

    private var sipStatusColor: Color {
        switch model.lineStatus {
        case .online: SIPLPalette.accentDeep
        case .connecting, .reconnecting, .notConfigured: SIPLPalette.warning
        case .error: SIPLPalette.danger
        case .offline: .secondary
        }
    }

    private func validateAndConnect() {
        guard !settings.sipServer.isEmpty, !settings.sipUsername.isEmpty, !settings.sipPassword.isEmpty else {
            validationMessage = "ЗАПОЛНИТЕ СЕРВЕР, ЛОГИН И ПАРОЛЬ"
            return
        }
        validationMessage = "ПОДКЛЮЧАЕМСЯ К SIP-СЕРВЕРУ…"
        settings.lineShouldConnect = true
        model.applySIPSettings()
    }
}

private struct ThemeOption: View {
    let theme: SIPLTheme
    let selected: Bool
    let action: () -> Void

    private var isDark: Bool { theme == .dark }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isDark ? SIPLPalette.darkSurface : SIPLPalette.warmLight)
                    Rectangle()
                        .fill(SIPLPalette.accent)
                        .frame(width: 22, height: 4)
                        .padding(6)
                    if theme == .system {
                        Image(systemName: "circle.lefthalf.filled")
                            .font(SIPLFont.system(size: 13, weight: .bold))
                            .foregroundStyle(isDark ? .white : SIPLPalette.ink)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(height: 34)
                Text(theme.rawValue.uppercased())
                    .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(selected ? SIPLPalette.accentDeep : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? SIPLPalette.accent.opacity(0.16) : Color.primary.opacity(0.035))
            .overlay(Rectangle().stroke(selected ? SIPLPalette.accent : Color.primary.opacity(0.26), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(SIPLHoverButtonStyle())
    }
}

private struct SettingSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title)
                .font(SIPLFont.system(size: 13, weight: .black, design: .monospaced))
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider().opacity(0.75) }
    }
}

private struct SettingDescription: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(SIPLFont.system(size: 14, weight: .bold))
            Text(subtitle).font(SIPLFont.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

private struct VolumeSettingRow: View {
    let title: String
    let subtitle: String
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                SettingDescription(title: title, subtitle: subtitle)
                Spacer(minLength: 12)
                Text("\(Int(value * 100))%")
                    .font(SIPLFont.system(size: 13, weight: .black, design: .monospaced))
                    .foregroundStyle(SIPLPalette.accentDeep)
                    .frame(width: 44, alignment: .trailing)
            }
            Slider(value: $value, in: 0...1, step: 0.05)
                .tint(SIPLPalette.accent)
        }
    }
}

private struct SettingsToggle: View {
    @Binding var isOn: Bool
    let title: String
    let subtitle: String

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .center, spacing: 12) {
                SettingDescription(title: title, subtitle: subtitle)
                Spacer(minLength: 12)
                Toggle("", isOn: $isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(SIPLPalette.accent)
                    .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SIPLHoverButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "Включено" : "Выключено")
    }
}

private struct CompactField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var secure = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).referenceFieldLabel()
            Group {
                if secure { SecureField(placeholder, text: $text) }
                else { TextField(placeholder, text: $text) }
            }
            .textFieldStyle(.plain)
            .font(SIPLFont.system(size: 12, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 10)
            .frame(height: 36)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.5), lineWidth: 1))
        }
        .frame(maxWidth: .infinity)
    }
}

private struct CompactAudioPicker: View {
    let title: String
    @Binding var selection: String
    let devices: [AudioDeviceInfo]
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased()).referenceFieldLabel()
            Picker(title, selection: $selection) {
                Text("Как в системе").tag("system")
                ForEach(devices) { Text($0.name).tag($0.stringID) }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
        }
    }
}

private struct TonePicker: View {
    let title: String
    @Binding var selection: SIPLSound
    let options: [SIPLSound]
    let preview: (SIPLSound) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased()).referenceFieldLabel()
            HStack(spacing: 8) {
                Picker(title, selection: $selection) {
                    ForEach(options) { sound in
                        Text(sound.title).tag(sound)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                Button("СЛУШАТЬ") { preview(selection) }
                    .referenceAction(accented: false)
                    .frame(width: 100)
            }
        }
        .onChange(of: selection) { _, sound in preview(sound) }
    }
}

private extension View {
    func referenceAction(accented: Bool) -> some View {
        self.buttonStyle(ReferenceActionButtonStyle(accented: accented))
    }

    func referenceFieldLabel() -> some View {
        self.font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(.secondary)
    }
}

private struct ReferenceActionButtonStyle: ButtonStyle {
    let accented: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SIPLFont.system(size: 12, weight: .black, design: .monospaced))
            .foregroundStyle(accented ? SIPLPalette.ink : .primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(height: 39)
            .background(accented ? SIPLPalette.accent : Color.clear)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.65), lineWidth: 1))
            .contentShape(Rectangle())
            .siplButtonFeedback(isPressed: configuration.isPressed)
    }
}
