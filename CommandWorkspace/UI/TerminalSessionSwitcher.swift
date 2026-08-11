import SwiftUI

struct TerminalSessionSwitcher: View {
    let registry: TerminalSessionRegistry

    var body: some View {
        Menu {
            ForEach(Array(registry.sessions.enumerated()), id: \.element.id) { index, session in
                sessionButton(session, index: index)
            }

            Divider()

            Button {
                registry.createSession()
            } label: {
                Label("New session", systemImage: "plus")
            }
            .keyboardShortcut("t", modifiers: .command)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor(for: registry.selectedSession))
                    .frame(width: 7, height: 7)
                    .fixedSize()
                    .accessibilityHidden(true)

                Text(registry.selectedSession.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("terminal.sessionSwitcher")
        .accessibilityLabel(
            "\(registry.selectedSession.title), "
                + "\(statusLabel(for: registry.selectedSession)), session switcher"
        )
        .accessibilityHint("Opens the list of terminal sessions")
    }

    @ViewBuilder
    private func sessionButton(_ session: TerminalSession, index: Int) -> some View {
        if index < 9 {
            sessionSelectionButton(session)
                .keyboardShortcut(
                    KeyEquivalent(Character(String(index + 1))),
                    modifiers: .command
                )
        } else {
            sessionSelectionButton(session)
        }
    }

    private func sessionSelectionButton(_ session: TerminalSession) -> some View {
        Button {
            registry.select(session.id)
        } label: {
            Label {
                Text("\(session.title) · \(statusLabel(for: session))")
            } icon: {
                Image(systemName: session.id == registry.selectedID ? "checkmark.circle.fill" : "circle")
            }
        }
        .accessibilityLabel(
            "\(session.title), \(statusLabel(for: session))"
                + (session.id == registry.selectedID ? ", selected" : "")
        )
    }

    private func statusLabel(for session: TerminalSession) -> String {
        session.store.isRunning ? "running" : "ready"
    }

    private func statusColor(for session: TerminalSession) -> Color {
        if session.store.isRunning { return .green }
        if session.store.latestRun?.status == .interrupted { return .orange }
        return .secondary
    }
}
