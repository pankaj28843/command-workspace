import SwiftUI

struct TerminalSessionMenu: View {
    let session: TerminalSession
    let registry: TerminalSessionRegistry
    @State private var renamePresented = false
    @State private var proposedTitle = ""

    private var store: TerminalStore { session.store }

    var body: some View {
        Menu {
            Button {
                store.clearHistory()
            } label: {
                Label("Clear history", systemImage: "text.badge.minus")
            }
            .disabled(!store.canManageSession || store.runs.isEmpty)

            Button {
                registry.createSession()
            } label: {
                Label("New session", systemImage: "plus.rectangle.on.rectangle")
            }

            Button {
                proposedTitle = session.title
                renamePresented = true
            } label: {
                Label("Rename session", systemImage: "pencil")
            }

            Button(role: .destructive) {
                registry.close(session.id)
            } label: {
                Label("Close session", systemImage: "xmark.rectangle")
            }
            .disabled(!registry.canClose(session.id))
        } label: {
            Image(systemName: "ellipsis")
                .font(.caption.weight(.semibold))
                .frame(minWidth: 28, minHeight: 28)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("terminal.sessionMenu")
        .accessibilityLabel("Session actions")
        .alert("Rename session", isPresented: $renamePresented) {
            TextField("Session name", text: $proposedTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                registry.rename(session.id, to: proposedTitle)
            }
        }
    }
}
