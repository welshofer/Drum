import SwiftUI

struct TerminalSettingsView: View {
    @AppStorage(TerminalClipboardPolicy.writesAllowedKey) private var allowClipboardWrites = false
    @AppStorage(DockBell.enabledKey) private var bellInDock = true
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        Form {
            Section {
                Toggle("Use Option as Meta key", isOn: $state.optionAsMeta)
            } header: {
                Text("Keyboard")
            } footer: {
                Text("Meta shortcuts work in shells and editors such as Emacs. Turn this off to type the characters your keyboard layout puts on Option, such as brackets or @. Option with the arrow keys or Delete works either way.")
            }
            Section {
                Picker("Scrollback", selection: $state.scrollback) {
                    ForEach(AppState.scrollbackChoices, id: \.self) { Text("\($0) lines") }
                }
            } header: {
                Text("History")
            } footer: {
                Text("More lines use more memory and make resizing the window slower. Choosing fewer removes the oldest lines.")
            }
            Section {
                Toggle("Show bells in the Dock", isOn: $bellInDock)
            } header: {
                Text("Bell")
            } footer: {
                Text("When a program rings the bell while Drum is in the background, the Dock icon bounces once and keeps a badge until you return.")
            }
            Section {
                Toggle("Allow programs to write to the clipboard", isOn: $allowClipboardWrites)
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Includes remote programs running over SSH. Programs cannot read your clipboard. Copy and Paste remain available from the Edit menu.")
            }
        }
        .formStyle(.grouped)
    }
}
