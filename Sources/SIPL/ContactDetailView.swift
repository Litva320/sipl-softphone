import SwiftUI

struct ContactDetailView: View {
    @EnvironmentObject private var model: AppModel
    @State private var reminderChoicesVisible = false
    @State private var customReminderVisible = false
    @State private var customReminderDate = Date().addingTimeInterval(60 * 60)

    var body: some View {
        Group {
            if let contact = model.selectedContact {
                VStack(spacing: 0) {
                    actionStrip

                    reminderRow(contact)
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .bottom) { Divider().opacity(0.55) }

                    if model.selectedNoteVisible {
                        noteEditor(contact)
                            .transition(.opacity)
                    } else {
                        interactionHistory(contact)
                            .transition(.opacity)
                    }
                }
            } else {
                VStack(spacing: 7) {
                    Image(systemName: "clock.arrow.circlepath").font(SIPLFont.system(size: 22))
                    Text("ВЫБЕРИТЕ НОМЕР ДЛЯ ИСТОРИИ")
                        .font(SIPLFont.system(size: 10, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    private var actionStrip: some View {
        HStack(spacing: 0) {
            Button(action: model.closeSelectedContactDetail) {
                Image(systemName: "xmark")
                    .font(SIPLFont.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 36)
                    .background(Color.primary.opacity(0.045))
                    .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
            .overlay(alignment: .trailing) { Divider().opacity(0.55) }
            .help("Закрыть карточку номера")

            Button {
                withAnimation(.easeInOut(duration: 0.18)) { model.selectedNoteVisible.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: model.selectedNoteVisible ? "clock.arrow.circlepath" : "note.text")
                        .font(SIPLFont.system(size: 14, weight: .bold))
                    Text(model.selectedNoteVisible ? "ИСТОРИЯ ЗВОНКОВ" : "ДОБАВИТЬ ЗАМЕТКУ")
                        .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(model.selectedNoteVisible ? SIPLPalette.ink : .primary)
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                .background(model.selectedNoteVisible ? SIPLPalette.accent : Color.primary.opacity(0.045))
                .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
            .help(model.selectedNoteVisible ? "Вернуться к истории" : "Открыть заметку")
        }
        .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38, alignment: .leading)
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }

    private func noteEditor(_ contact: Contact) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("ЗАМЕТКА К АБОНЕНТУ")
                Spacer()
                Text("АВТОСОХРАНЕНИЕ")
            }
            .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(.secondary)
            TextEditor(text: Binding(
                get: { contact.note },
                set: { model.updateSelectedContact(note: $0) }
            ))
            .font(SIPLFont.system(size: 12, weight: .medium))
            .scrollContentBackground(.hidden)
            .padding(8)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.38), lineWidth: 1))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    private func interactionHistory(_ contact: Contact) -> some View {
        let relatedCalls = model.calls
            .filter { normalizePhone($0.phone) == contact.normalizedPhone }
            .sorted { $0.startedAt > $1.startedAt }
        let unsuccessful: [CallResult] = [.missed, .noAnswer, .rejected, .cancelled, .failed]
        let incoming = relatedCalls.filter { $0.direction == .incoming && !unsuccessful.contains($0.result) }.count
        let outgoing = relatedCalls.filter { $0.direction == .outgoing && !unsuccessful.contains($0.result) }.count
        let unanswered = relatedCalls.filter { unsuccessful.contains($0.result) }.count

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                metric("ВХОД", incoming)
                metric("ИСХОД", outgoing)
                metric("НЕДОЗВ.", unanswered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 30)
            .overlay(alignment: .bottom) { Divider().opacity(0.45) }

            ForEach(Array(relatedCalls.prefix(5))) { item in
                HStack {
                    Text(item.startedAt.callListDate.uppercased())
                        .frame(width: 58, alignment: .leading)
                    Text(interactionTitle(item))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer()
                    Text(item.durationText)
                        .lineLimit(1)
                        .frame(width: 50, alignment: .trailing)
                    CallHistoryDirectionIcon(call: item)
                }
                .font(SIPLFont.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
                .overlay(alignment: .bottom) { Divider().opacity(0.35) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
    }

    private func metric(_ title: String, _ value: Int) -> some View {
        Text("\(title) \(value)")
            .font(SIPLFont.system(size: 11, weight: .black, design: .monospaced))
            .foregroundStyle(value > 0 ? SIPLPalette.accentDeep : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func interactionTitle(_ item: CallRecord) -> String {
        switch item.result {
        case .missed, .noAnswer, .rejected, .cancelled, .failed:
            "НЕДОЗВОН"
        case .completed:
            item.direction == .incoming ? "ВХОДЯЩИЙ" : "ИСХОДЯЩИЙ"
        }
    }

    @ViewBuilder
    private func reminderRow(_ contact: Contact) -> some View {
        VStack(spacing: 0) {
            if let reminder = model.reminder(for: contact.id) {
                HStack(spacing: 8) {
                    Image(systemName: "bell.fill")
                        .foregroundStyle(SIPLPalette.accentDeep)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ПЕРЕЗВОНИТЬ")
                            .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                        Text(reminder.fireAt.formatted(date: .abbreviated, time: .shortened).uppercased())
                            .font(SIPLFont.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer()
                    Button { model.cancelReminder(reminder) } label: {
                        Image(systemName: "xmark")
                            .font(SIPLFont.system(size: 10, weight: .bold))
                            .frame(width: 30, height: 30)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SIPLHoverButtonStyle())
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Color.primary.opacity(0.035))
            } else {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        reminderChoicesVisible.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bell.badge")
                            .foregroundStyle(SIPLPalette.accentDeep)
                        Text("НАПОМНИТЬ О ПЕРЕЗВОНЕ")
                            .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                        Spacer()
                        Image(systemName: reminderChoicesVisible ? "chevron.up" : "chevron.down")
                            .font(SIPLFont.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
                .background(Color.primary.opacity(0.035))

                if reminderChoicesVisible {
                    reminderChoices(contact)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .popover(isPresented: $customReminderVisible) { customReminderPicker(contact) }
    }

    private func reminderChoices(_ contact: Contact) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                reminderChoice("15 МИН") { scheduleReminder(for: contact, after: 15 * 60) }
                Divider()
                reminderChoice("1 ЧАС") { scheduleReminder(for: contact, after: 60 * 60) }
                Divider()
                reminderChoice("3 ЧАСА") { scheduleReminder(for: contact, after: 3 * 60 * 60) }
                Divider()
                reminderChoice("ЗАВТРА") { scheduleReminder(for: contact, at: tomorrowAtTen) }
            }
            .frame(height: 38)

            Divider().opacity(0.55)

            Button {
                customReminderDate = Date().addingTimeInterval(60 * 60)
                reminderChoicesVisible = false
                customReminderVisible = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "calendar.badge.clock")
                    Text("СВОЁ ВРЕМЯ")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(SIPLFont.system(size: 9, weight: .bold))
                }
                .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                .foregroundStyle(SIPLPalette.accent)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(SIPLPalette.ink)
        .foregroundStyle(.white)
        .overlay(Rectangle().stroke(Color.white.opacity(0.16), lineWidth: 1))
    }

    private func reminderChoice(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(SIPLFont.system(size: 9, weight: .black, design: .monospaced))
                .foregroundStyle(SIPLPalette.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(SIPLHoverButtonStyle())
    }

    private func scheduleReminder(for contact: Contact, after interval: TimeInterval) {
        model.scheduleReminder(for: contact, at: Date().addingTimeInterval(interval))
        reminderChoicesVisible = false
    }

    private func scheduleReminder(for contact: Contact, at date: Date) {
        model.scheduleReminder(for: contact, at: date)
        reminderChoicesVisible = false
    }

    private var tomorrowAtTen: Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86_400)
        return calendar.date(bySettingHour: 10, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    private func customReminderPicker(_ contact: Contact) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "calendar.badge.clock")
                    .foregroundStyle(SIPLPalette.accentDeep)
                Text("СВОЁ ВРЕМЯ")
                    .font(SIPLFont.system(size: 11, weight: .black, design: .monospaced))
            }

            DatePicker(
                "",
                selection: $customReminderDate,
                in: Date()...,
                displayedComponents: [.date, .hourAndMinute]
            )
            .labelsHidden()
            .datePickerStyle(.field)

            Button {
                model.scheduleReminder(for: contact, at: customReminderDate)
                customReminderVisible = false
            } label: {
                Text("СОХРАНИТЬ НАПОМИНАНИЕ")
                    .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(SIPLPalette.ink)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(SIPLPalette.accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
        }
        .padding(14)
        .frame(width: 250)
    }
}
