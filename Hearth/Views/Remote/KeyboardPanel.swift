import SwiftUI

struct KeyboardPanel: View {
    @Environment(HomeStore.self) private var store
    let tv: Device

    @AppStorage("keyboard.live") private var live = true
    @State private var text = ""
    @State private var suppressNextChange = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Type on TV", systemImage: "keyboard")
                        .font(.headline)
                    Spacer()
                    Toggle("Live", isOn: $live)
                        .labelsHidden()
                        .tint(.accentColor)
                    Text(live ? "Live" : "On send")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                TextField("Search, passwords, anything…", text: $text)
                    .focused($focused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .padding(14)
                    .glassCard(18)
                    .onSubmit { submit() }
                    .onChange(of: text) { old, new in
                        if suppressNextChange {
                            suppressNextChange = false
                            return
                        }
                        guard live else { return }
                        sendDiff(old: old, new: new)
                    }
                Text(live ? "Letters appear on the TV as you type. Put the cursor in a text box on the TV first." :
                        "Type here, then tap Send.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .foregroundStyle(.white)
            .padding(16)
            .glassCard(26)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 12) {
                    if !live {
                        KeyChip(title: "Send", symbol: "paperplane.fill", prominent: true) {
                            store.typeText(tv, text)
                            text = ""
                        }
                        .disabled(text.isEmpty)
                    }
                    KeyChip(title: "Delete", symbol: "delete.left.fill") {
                        if live, !text.isEmpty {
                            // The text change sends the delete to the TV.
                            text.removeLast()
                        } else {
                            store.sendKey(tv, .delete)
                        }
                    }
                    KeyChip(title: "Enter", symbol: "return") { store.sendKey(tv, .enter) }
                }
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 12) {
                    KeyChip(title: "Clear TV field", symbol: "xmark.circle.fill") {
                        store.sendKeys(tv, .delete, count: 40)
                        if !text.isEmpty {
                            suppressNextChange = true
                            text = ""
                        }
                    }
                    KeyChip(title: "Keyboard", symbol: "keyboard.chevron.compact.down") { focused.toggle() }
                }
            }

            HStack(spacing: 12) {
                RemoteKey(symbol: "chevron.left") { store.sendKey(tv, .left) }
                RemoteKey(symbol: "chevron.up") { store.sendKey(tv, .up) }
                RemoteKey(symbol: "chevron.down") { store.sendKey(tv, .down) }
                RemoteKey(symbol: "chevron.right") { store.sendKey(tv, .right) }
                RemoteKey(symbol: "arrow.uturn.backward") { store.sendKey(tv, .back) }
            }
        }
    }

    private func submit() {
        if live {
            store.sendKey(tv, .enter)
            if !text.isEmpty {
                suppressNextChange = true
                text = ""
            }
        } else {
            store.typeText(tv, text)
            store.sendKey(tv, .enter)
            text = ""
        }
        focused = true
    }

    /// Sends only what changed since the last keystroke.
    private func sendDiff(old: String, new: String) {
        if new.hasPrefix(old) {
            store.typeText(tv, String(new.dropFirst(old.count)))
        } else if old.hasPrefix(new) {
            store.sendKeys(tv, .delete, count: old.count - new.count)
        } else {
            // Edited in the middle: clear what we typed and resend everything.
            store.sendKeys(tv, .delete, count: old.count)
            store.typeText(tv, new)
        }
    }
}

private struct KeyChip: View {
    let title: String
    let symbol: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassCapsule(tint: prominent ? Color.accentColor.opacity(0.7) : nil, interactive: true)
    }
}
