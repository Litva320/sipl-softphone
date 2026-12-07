import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(SIPLFont.system(size: 16, weight: .bold))
                TextField("Номер или заметка", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(SIPLFont.system(size: 13, weight: .semibold, design: .monospaced))
                if !model.searchText.isEmpty {
                    Button { model.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(SIPLHoverButtonStyle())
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 54)
            .overlay(alignment: .bottom) { Divider().opacity(0.7) }

            HStack(spacing: 0) {
                ForEach(HistoryFilter.allCases) { filter in
                    Button { model.historyFilter = filter } label: {
                        Text(shortTitle(filter))
                            .font(SIPLFont.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(model.historyFilter == filter ? SIPLPalette.ink : .secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(model.historyFilter == filter ? SIPLPalette.accent : Color.clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SIPLHoverButtonStyle())
                    .overlay(alignment: .trailing) { Divider().opacity(0.5) }
                }
            }
            .frame(height: 36)
            .overlay(alignment: .bottom) { Divider().opacity(0.7) }

            if model.filteredCalls.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "phone.badge.clock").font(SIPLFont.system(size: 26))
                    Text("НИЧЕГО НЕ НАЙДЕНО")
                        .font(SIPLFont.system(size: 11, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.filteredCalls) { call in
                            ReferenceCallRow(call: call)

                            if model.selectedContactDetailVisible,
                               model.selectedCallID == call.id {
                                ContactDetailView()
                                    .id(model.selectedCallID)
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
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .animation(.easeInOut(duration: 0.24), value: model.selectedContactDetailVisible)
    }

    private func shortTitle(_ filter: HistoryFilter) -> String {
        switch filter {
        case .all: "ВСЕ"
        case .missed: "ПРОПУЩ."
        case .incoming: "ВХОД."
        case .outgoing: "ИСХОД."
        }
    }
}
