import AppKit
import SwiftUI

private extension NSTextView {
    func applySIPLSelectionLayout(font: NSFont?, alignment: NSTextAlignment) {
        self.font = font
        self.alignment = alignment
        self.textContainerInset = .zero
        self.textContainer?.lineFragmentPadding = 0
        self.drawsBackground = false
    }
}

private extension NSTextField {
    func applySIPLFieldLayout() {
        cell?.truncatesLastVisibleLine = true
    }
}

/// A compact AppKit text field that selects the whole number on the first click.
/// This keeps the normal macOS copy shortcuts available on every phone number.
struct SelectablePhoneNumber: NSViewRepresentable {
    let text: String
    var font: NSFont = SIPLFont.nsFont(ofSize: 17, weight: .semibold)
    var textColor: NSColor = .labelColor
    var alignment: NSTextAlignment = .left

    func makeNSView(context: Context) -> SelectingPhoneTextField {
        let field = SelectingPhoneTextField()
        field.isEditable = false
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.alignment = alignment
        field.font = font
        field.textColor = textColor
        field.stringValue = text
        field.toolTip = text
        field.applySIPLFieldLayout()
        configureFlexibleWidth(field)
        return field
    }

    func updateNSView(_ field: SelectingPhoneTextField, context: Context) {
        if field.font?.isEqual(font) != true { field.font = font }
        if field.textColor?.isEqual(textColor) != true { field.textColor = textColor }
        if field.alignment != alignment { field.alignment = alignment }
        if field.stringValue != text { field.stringValue = text }
        if field.toolTip != text { field.toolTip = text }
    }

    private func configureFlexibleWidth(_ field: NSTextField) {
        // Long phone numbers must yield space to the action buttons instead
        // of widening the parent HStack beyond the window.
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.cell?.truncatesLastVisibleLine = true
    }

    final class SelectingPhoneTextField: NSTextField {
        override func mouseDown(with event: NSEvent) {
            // NSTextField swaps its drawing cell for the shared AppKit field
            // editor during selection. Configure that editor before the
            // swap, otherwise its default insets produce a visible jump.
            if let editor = window?.fieldEditor(true, for: self) as? NSTextView {
                editor.applySIPLSelectionLayout(font: font, alignment: alignment)
            }
            super.mouseDown(with: event)
            DispatchQueue.main.async { [weak self] in
                guard let self, let editor = self.currentEditor() as? NSTextView else { return }
                editor.applySIPLSelectionLayout(font: self.font, alignment: self.alignment)
                editor.selectAll(nil)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let character = event.charactersIgnoringModifiers?.lowercased()
            if flags.contains(.control), character == "c" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(stringValue, forType: .string)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }
}

/// SwiftUI owns row placement in lazy lists, including animated detail panels.
/// Keep both the hit target and selection in that same coordinate system.
struct DelayedPhoneRowNumber: View {
    let text: String
    var font: NSFont = SIPLFont.nsFont(ofSize: 17, weight: .semibold)
    var textColor: NSColor = .labelColor
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void

    @FocusState private var isFocused: Bool
    @State private var lastClickTimestamp: TimeInterval?
    @State private var pendingSingleClick: DispatchWorkItem?
    private let doubleClickWindow: TimeInterval = 0.2

    var body: some View {
        Text(text)
            .font(Font(font))
            .foregroundStyle(Color(nsColor: textColor))
            .lineLimit(1)
            .truncationMode(.tail)
            .background(isFocused ? Color(nsColor: .selectedTextBackgroundColor) : .clear)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onTapGesture { handleClick() }
            .onCopyCommand { [NSItemProvider(object: text as NSString)] }
            .onKeyPress(keys: ["c"]) { press in
                guard press.modifiers.contains(.control) else { return .ignored }
                copyNumber()
                return .handled
            }
            .contextMenu {
                Button("Копировать номер") { copyNumber() }
            }
            .help(text)
            .onDisappear { cancelPendingClick() }
            .onChange(of: text) { _, _ in cancelPendingClick() }
    }

    private func handleClick() {
        let timestamp = ProcessInfo.processInfo.systemUptime
        if let lastClickTimestamp,
           timestamp - lastClickTimestamp <= doubleClickWindow {
            cancelPendingClick()
            onDoubleClick()
            return
        }

        pendingSingleClick?.cancel()
        lastClickTimestamp = timestamp
        let action = DispatchWorkItem {
            pendingSingleClick = nil
            isFocused = true
            onSingleClick()
        }
        pendingSingleClick = action
        DispatchQueue.main.asyncAfter(deadline: .now() + doubleClickWindow, execute: action)
    }

    private func cancelPendingClick() {
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
        lastClickTimestamp = nil
    }

    private func copyNumber() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
