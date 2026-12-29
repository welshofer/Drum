import AppKit
import SwiftUI

/// Return looks further back, like the up arrow; Shift-Return looks ahead.
struct FindBar: View {
    @Bindable var search: TerminalSearch
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Find in terminal", text: $search.term)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .autocorrectionDisabled()
                .focused($isFocused)
                .onKeyPress(keys: [.return, .escape]) { press in
                    search.handle(press.key, shift: press.modifiers.contains(.shift), composing: isComposing) ? .handled : .ignored
                }
            if !search.status.isEmpty {
                Text(search.status).monospacedDigit().foregroundStyle(.secondary)
            }
            Group {
                Button("Previous match", systemImage: "chevron.up") { search.findOlder() }
                Button("Next match", systemImage: "chevron.down") { search.findNewer() }
            }
            .disabled(search.term.isEmpty)
            Button("Close find bar", systemImage: "xmark") { search.dismiss() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
        .onExitCommand { if !isComposing { search.dismiss() } }
        .onAppear { isFocused = true }
        .onChange(of: search.focusRequests) { isFocused = true }
    }

    private var isComposing: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }
}

extension TerminalSearch {
    /// Handles a key in the find field, or leaves it to the field: Return and
    /// Escape belong to an input method while it is composing.
    func handle(_ key: KeyEquivalent, shift: Bool, composing: Bool) -> Bool {
        guard !composing else { return false }
        switch key {
        case .return: if shift { findNewer() } else { findOlder() }
        // Text completion in the field can keep it from onExitCommand.
        case .escape: dismiss()
        default: return false
        }
        return true
    }
}
