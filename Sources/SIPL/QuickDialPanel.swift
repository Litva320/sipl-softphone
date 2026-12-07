import SwiftUI

struct QuickDialPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isPresented: Bool

    @State private var addFormPresented = false
    @State private var contactsPresented = false
    @State private var phoneText = ""
    @State private var nameText = ""
    @State private var validationMessage = ""

    private var surface: Color {
        colorScheme == .dark
            ? Color(red: 0.055, green: 0.058, blue: 0.06)
            : Color(red: 0.965, green: 0.955, blue: 0.925)
    }

    private var sortedEntries: [QuickDialEntry] {
        settings.quickDials.sorted { lhs, rhs in
            switch settings.quickDialSort {
            case .pinnedFirst:
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return nameOrder(lhs, rhs)
            case .name:
                return nameOrder(lhs, rhs)
            case .phone:
                if lhs.normalizedPhone != rhs.normalizedPhone {
                    return lhs.normalizedPhone.localizedStandardCompare(rhs.normalizedPhone) == .orderedAscending
                }
                return lhs.createdAt < rhs.createdAt
            case .recentlyUsed:
                let lhsDate = lhs.lastUsedAt ?? .distantPast
                let rhsDate = rhs.lastUsedAt ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return nameOrder(lhs, rhs)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            panelHeader
            sortBar
            if addFormPresented {
                addForm
            }

            if sortedEntries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(sortedEntries) { entry in
                            QuickDialRow(
                                entry: entry,
                                onCall: { call(entry) },
                                onTogglePin: { model.toggleQuickDialPinned(entry) },
                                onDelete: { model.removeQuickDial(entry) }
                            )
                        }
                    }
                    .padding(12)
                }
                .scrollIndicators(.hidden)
            }
        }
        .frame(width: 314)
        .frame(maxHeight: 510)
        .background(surface)
        .overlay(Rectangle().stroke(Color.primary.opacity(colorScheme == .dark ? 0.72 : 0.8), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.30), radius: 16, y: 8)
        .accessibilityElement(children: .contain)
    }

    private var panelHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "phone.badge.plus")
                .font(SIPLFont.system(size: 18, weight: .black))
                .foregroundStyle(SIPLPalette.accent)
                .frame(width: 32, height: 32)
                .background(SIPLPalette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("БЫСТРЫЙ НАБОР")
                    .font(SIPLFont.system(size: 14, weight: .black, design: .monospaced))
                Text("Часто используемые номера")
                    .font(SIPLFont.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    addFormPresented.toggle()
                    if !addFormPresented { resetDraft() }
                }
            } label: {
                Image(systemName: addFormPresented ? "minus" : "plus")
                    .font(SIPLFont.system(size: 14, weight: .black))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
            .foregroundStyle(SIPLPalette.accent)
            .accessibilityLabel(addFormPresented ? "Закрыть добавление номера" : "Добавить номер в быстрый набор")

            Button { isPresented = false } label: {
                Image(systemName: "xmark")
                    .font(SIPLFont.system(size: 13, weight: .black))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
            .foregroundStyle(.secondary)
            .accessibilityLabel("Закрыть быстрый набор")
        }
        .padding(.horizontal, 14)
        .frame(height: 64)
        .overlay(alignment: .bottom) { Divider().opacity(0.75) }
    }

    private var sortBar: some View {
        HStack(spacing: 7) {
            Text("СОРТИРОВКА")
                .font(SIPLFont.system(size: 9, weight: .black, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            Menu {
                ForEach(QuickDialSort.allCases) { sort in
                    Button {
                        settings.quickDialSort = sort
                    } label: {
                        Label(sort.title, systemImage: settings.quickDialSort == sort ? "checkmark" : "circle")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                    Text(settings.quickDialSort.shortTitle)
                    Image(systemName: "chevron.down")
                        .font(SIPLFont.system(size: 8, weight: .black))
                }
                .font(SIPLFont.system(size: 9, weight: .black, design: .monospaced))
                .foregroundStyle(SIPLPalette.accentDeep)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .buttonStyle(SIPLHoverButtonStyle())
            .accessibilityLabel("Сортировка быстрого набора")
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("ДОБАВИТЬ НОМЕР")
                    .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(SIPLPalette.accent)
                Spacer()
                if !model.contacts.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { contactsPresented.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "person.2.fill")
                            Text("ИЗ КОНТАКТОВ")
                        }
                        .font(SIPLFont.system(size: 8, weight: .black, design: .monospaced))
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SIPLHoverButtonStyle())
                    .foregroundStyle(.secondary)
                }
            }

            entryField(symbol: "phone.fill", placeholder: "Номер", text: $phoneText, isPhone: true)
            entryField(symbol: "person.fill", placeholder: "Имя или подпись", text: $nameText, isPhone: false)

            if contactsPresented {
                contactsPicker
            }

            HStack(spacing: 8) {
                if !validationMessage.isEmpty {
                    Text(validationMessage)
                        .font(SIPLFont.system(size: 9, weight: .medium))
                        .foregroundStyle(SIPLPalette.danger)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    addEntry()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                        Text("ДОБАВИТЬ")
                    }
                    .font(SIPLFont.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(SIPLPalette.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(SIPLPalette.accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(SIPLHoverButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(SIPLPalette.accent.opacity(0.045))
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }

    private func entryField(
        symbol: String,
        placeholder: String,
        text: Binding<String>,
        isPhone: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(SIPLFont.system(size: 11, weight: .bold))
                .foregroundStyle(SIPLPalette.accentDeep)
                .frame(width: 18)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(SIPLFont.system(size: 12, weight: .semibold, design: .monospaced))
                .onSubmit { addEntry() }
                .textContentType(isPhone ? .telephoneNumber : .name)
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var contactsPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(model.contacts) { contact in
                    Button {
                        phoneText = contact.phone
                        nameText = contact.name
                        contactsPresented = false
                    } label: {
                        HStack(spacing: 5) {
                            Text(contact.initials)
                                .font(SIPLFont.system(size: 8, weight: .black, design: .monospaced))
                                .foregroundStyle(SIPLPalette.ink)
                                .frame(width: 20, height: 20)
                                .background(SIPLPalette.accent, in: Circle())
                            VStack(alignment: .leading, spacing: 1) {
                                Text(contact.displayName)
                                    .font(SIPLFont.system(size: 9, weight: .bold))
                                    .lineLimit(1)
                                Text(displayPhoneNumber(contact.phone))
                                    .font(SIPLFont.system(size: 8, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 34)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SIPLHoverButtonStyle())
                    .foregroundStyle(.primary)
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(height: 40)
    }

    private var emptyState: some View {
        VStack(spacing: 9) {
            Image(systemName: "star.circle")
                .font(SIPLFont.system(size: 30, weight: .medium))
                .foregroundStyle(SIPLPalette.accentDeep)
            Text("БЫСТРЫЙ НАБОР ПУСТ")
                .font(SIPLFont.system(size: 11, weight: .black, design: .monospaced))
            Text("Добавьте часто используемый номер\nкнопкой «+» сверху")
                .font(SIPLFont.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 42)
    }

    private func addEntry() {
        guard dialablePhone(phoneText) != nil else {
            validationMessage = "Введите номер телефона"
            return
        }
        model.addQuickDial(phone: phoneText, name: nameText)
        resetDraft()
        withAnimation(.easeOut(duration: 0.15)) { addFormPresented = false }
    }

    private func resetDraft() {
        phoneText = ""
        nameText = ""
        validationMessage = ""
        contactsPresented = false
    }

    private func call(_ entry: QuickDialEntry) {
        model.markQuickDialUsed(entry)
        isPresented = false
        model.callNumber(entry.phone, suggestedName: entry.name)
    }

    private func nameOrder(_ lhs: QuickDialEntry, _ rhs: QuickDialEntry) -> Bool {
        let names = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
        if names != .orderedSame { return names == .orderedAscending }
        return lhs.normalizedPhone.localizedStandardCompare(rhs.normalizedPhone) == .orderedAscending
    }
}

private struct QuickDialRow: View {
    @Environment(\.colorScheme) private var colorScheme

    let entry: QuickDialEntry
    let onCall: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onCall) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(entry.isPinned ? SIPLPalette.accent : SIPLPalette.accentDeep.opacity(0.78))
                            .frame(width: 34, height: 34)
                        Image(systemName: entry.isPinned ? "star.fill" : "phone.fill")
                            .font(SIPLFont.system(size: 14, weight: .black))
                            .foregroundStyle(SIPLPalette.ink)
                    }

                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.displayName.uppercased())
                                    .font(SIPLFont.system(size: 11, weight: .black, design: .monospaced))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                            }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(SIPLFont.system(size: 11, weight: .bold))
                        .foregroundStyle(SIPLPalette.accentDeep)
                }
                .padding(.leading, 9)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
            .accessibilityLabel("Позвонить: \(entry.displayName), \(entry.phone)")

            Button(action: onTogglePin) {
                Image(systemName: entry.isPinned ? "star.fill" : "star")
                    .font(SIPLFont.system(size: 13, weight: .bold))
                    .foregroundStyle(entry.isPinned ? SIPLPalette.accent : .secondary)
                    .frame(width: 30, height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
            .accessibilityLabel(entry.isPinned ? "Открепить номер" : "Закрепить номер")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(SIPLFont.system(size: 12, weight: .bold))
                    .foregroundStyle(SIPLPalette.danger.opacity(0.86))
                    .frame(width: 30, height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SIPLHoverButtonStyle())
            .accessibilityLabel("Удалить номер из быстрого набора")
        }
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color.black.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(entry.isPinned ? SIPLPalette.accent.opacity(0.32) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .overlay(alignment: .topLeading) {
            GeometryReader { proxy in
                let phoneWidth = max(0, proxy.size.width - 53 - 60)
                SelectablePhoneNumber(
                    text: displayPhoneNumber(entry.phone),
                    font: SIPLFont.nsFont(ofSize: 10, weight: .medium),
                    textColor: .secondaryLabelColor
                )
                .frame(width: phoneWidth, height: 17, alignment: .leading)
                .position(x: 53 + phoneWidth / 2, y: 36 + 17 / 2)
            }
        }
    }
}
