import SwiftUI
import UIKit

struct TerminalView: View {
    let session: TerminalSession
    let registry: TerminalSessionRegistry
    let usesSidebarSessionControls: Bool
    let onOpenHome: (() -> Void)?
    let onOpenTools: (() -> Void)?
    @FocusState private var inputFocused: Bool

    private let terminalBackground = Color(red: 0.045, green: 0.06, blue: 0.075)
    private let terminalText = Color(red: 0.91, green: 0.94, blue: 0.96)
    private let accent = Color(red: 0.38, green: 0.76, blue: 0.98)

    init(
        session: TerminalSession,
        registry: TerminalSessionRegistry,
        usesSidebarSessionControls: Bool = false,
        onOpenHome: (() -> Void)? = nil,
        onOpenTools: (() -> Void)? = nil
    ) {
        self.session = session
        self.registry = registry
        self.usesSidebarSessionControls = usesSidebarSessionControls
        self.onOpenHome = onOpenHome
        self.onOpenTools = onOpenTools
    }

    private var store: TerminalStore { session.store }

    var body: some View {
        VStack(spacing: 0) {
            sessionHeader

            Divider().overlay(.white.opacity(0.08))

            ScrollViewReader { proxy in
                ScrollView {
                    // The complete journal is unbounded, but the visible
                    // window is deliberately bounded below. A regular stack
                    // keeps that small window fully laid out so relaunches
                    // and accessibility queries can reach the newest run.
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(store.runs.suffix(3))) { run in
                            RunView(run: run, textColor: terminalText, accent: accent)
                                .id(run.id.rawValue)
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("terminal-bottom")
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    DispatchQueue.main.async {
                        scrollToLatest(proxy, animated: false)
                    }
                }
                .onChange(of: store.runs.count) { _, _ in
                    scrollToLatest(proxy, animated: true)
                }
                .onChange(of: store.runs.last?.transcript.count) { _, _ in
                    scrollToLatest(proxy, animated: false)
                }
                .onChange(of: store.runs.last?.status.label) { _, _ in
                    scrollToLatest(proxy, animated: false)
                }
            }

            Divider().overlay(.white.opacity(0.12))
            if inputFocused {
                shellAccessory
            }
            commandComposer
        }
        .background(terminalBackground)
        .foregroundStyle(terminalText)
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(terminalBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            if !usesSidebarSessionControls {
                ToolbarItem(placement: .principal) {
                    TerminalSessionSwitcher(registry: registry)
                }
            }
            if let onOpenHome {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onOpenHome) {
                        Image(systemName: "folder")
                    }
                    .accessibilityLabel("Home")
                }
            }
            if !usesSidebarSessionControls {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        registry.createSession()
                    } label: {
                        Image(systemName: "plus")
                            .frame(minWidth: 28, minHeight: 28)
                    }
                    .accessibilityIdentifier("terminal.newSession")
                    .accessibilityLabel("New session")
                    .keyboardShortcut("t", modifiers: .command)
                }
            }
            if let onOpenTools {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onOpenTools) {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Workspace options")
                }
            }
        }
        .onAppear {
            inputFocused = true
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy, animated: Bool) {
        guard !store.runs.isEmpty else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.15)) {
                proxy.scrollTo("terminal-bottom", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("terminal-bottom", anchor: .bottom)
        }
    }

    private var sessionHeader: some View {
        let status = sessionStatus

        return HStack(spacing: 8) {
            Circle()
                .fill(status.color)
                .frame(width: 7, height: 7)
                .accessibilityLabel(status.accessibilityLabel)

            Text(store.currentDirectory)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .lineLimit(1)

            Text("·")
                .foregroundStyle(.secondary)

            Text(store.runtime.descriptor.name)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            shellPicker

            Spacer(minLength: 12)

            TerminalSessionMenu(
                session: session,
                registry: registry
            )

            Button(action: copyTranscript) {
                Image(systemName: "doc.on.doc")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            .disabled(store.runs.isEmpty)
            .accessibilityIdentifier("terminal.copyAll")
            .accessibilityLabel("Copy all terminal history")

            Text(status.label)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(status.color)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(store.currentDirectory) · \(store.runtime.descriptor.name) · "
                + "\(store.selectedShell.displayName) · \(status.accessibilityLabel)"
        )
        .accessibilityIdentifier("terminalContext")
    }

    private var shellPicker: some View {
        Menu {
            ForEach(ShellProfile.allCases) { shell in
                Button {
                    store.selectShell(shell)
                } label: {
                    Label(shell.displayName, systemImage: shell == store.selectedShell ? "checkmark" : "terminal")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(store.selectedShell.rawValue)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.system(.caption, design: .monospaced).weight(.semibold))
        }
        .accessibilityIdentifier("shellPicker")
        .accessibilityLabel("Shell: \(store.selectedShell.displayName)")
        .disabled(!store.canSelectShell)
    }

    private var sessionStatus: SessionStatus {
        guard let latestRun = store.latestRun else { return .ready }
        switch latestRun.status {
        case .running:
            return .running
        case .stopping:
            return .stopping
        case .interrupted:
            return .interrupted
        case .succeeded, .failed, .cancelled:
            return .ready
        }
    }

    private var shellAccessory: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    if store.canSendTerminalInput {
                        store.sendTerminalInput(ShellInput.tab)
                    } else {
                        store.appendInput("\t")
                    }
                } label: {
                    Text("Tab")
                }
                .accessibilityIdentifier("keyboard.tab")
                .accessibilityLabel("Tab")

                Button {
                    if store.canSendTerminalInput {
                        store.sendTerminalInput(ShellInput.escape)
                    } else {
                        store.clearInput()
                    }
                } label: {
                    Text("Esc")
                }
                .accessibilityIdentifier("keyboard.escape")
                .accessibilityLabel("Escape")

                Button {
                    if store.canSendTerminalInput {
                        store.sendTerminalInput(ShellInput.cursorUp)
                    } else {
                        store.historyPrevious()
                    }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .accessibilityIdentifier("keyboard.historyPrevious")
                .accessibilityLabel("Previous command")

                Button {
                    if store.canSendTerminalInput {
                        store.sendTerminalInput(ShellInput.cursorDown)
                    } else {
                        store.historyNext()
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .accessibilityIdentifier("keyboard.historyNext")
                .accessibilityLabel("Next command")

                Button {
                    store.handleControlC()
                } label: {
                    Text("⌃C")
                }
                .accessibilityIdentifier("keyboard.controlC")
                .accessibilityLabel(store.isRunning ? "Stop command" : "Clear input")

                Button {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.selectAll(_:)),
                        to: nil,
                        from: nil,
                        for: nil
                    )
                } label: {
                    Text("Input all")
                }
                .accessibilityIdentifier("keyboard.selectAll")
                .accessibilityLabel("Select all input")

                Button(action: copyTranscript) {
                    Text("Copy all")
                }
                .accessibilityIdentifier("keyboard.copy")
                .accessibilityLabel("Copy all terminal history")
                .disabled(store.runs.isEmpty)

                Button {
                    guard let pasted = UIPasteboard.general.string else { return }
                    if store.canSendTerminalInput {
                        store.sendTerminalText(pasted)
                    } else {
                        store.appendInput(pasted)
                    }
                } label: {
                    Text("Paste")
                }
                .accessibilityIdentifier("keyboard.paste")
                .accessibilityLabel("Paste from clipboard")

                Spacer(minLength: 0)

                Button {
                    inputFocused = false
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                }
                .accessibilityIdentifier("keyboard.dismiss")
                .accessibilityLabel("Dismiss keyboard")
            }
            .font(.system(.caption, design: .monospaced).weight(.semibold))
            .buttonStyle(.bordered)
            .tint(accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .frame(minHeight: 42)
        .background(terminalBackground.opacity(0.98))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shellAccessory")
    }

    private var commandComposer: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(store.canSendTerminalInput ? "stdin >" : "\(store.currentDirectory) %")
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .accessibilityHidden(true)

            TextField(store.canSendTerminalInput ? "terminal input" : "command", text: Binding(
                get: { store.commandText },
                set: { updateComposerText($0) }
            ))
            .font(.system(.body, design: .monospaced))
            .foregroundStyle(terminalText)
            .textFieldStyle(.plain)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .accessibilityIdentifier("command")
            .accessibilityLabel(store.canSendTerminalInput ? "Terminal input" : "Command")
            .focused($inputFocused)
            .submitLabel(.return)
            .onSubmit {
                if store.canSendTerminalInput {
                    store.submitTerminalInput()
                } else {
                    store.submit()
                }
                inputFocused = true
            }
            .onKeyPress(phases: [.down, .repeat]) { press in
                handleHardwareKeyPress(press)
            }

            if store.isRunning {
                Button {
                    store.cancel()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.bold))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
                .accessibilityIdentifier("interruptButton")
                .accessibilityLabel("Interrupt")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(terminalBackground)
    }

    private func updateComposerText(_ text: String) {
        store.setCommandText(text)
    }

    private func copyTranscript() {
        guard !store.transcriptText.isEmpty else { return }
        UIPasteboard.general.string = store.transcriptText
    }

    private func handleHardwareKeyPress(_ press: KeyPress) -> KeyPress.Result {
        let action = TerminalKeyRouter.action(
            for: TerminalHardwareKeyboard.stroke(for: press),
            commandIsRunning: store.isRunning
        )
        switch action {
        case .passThrough:
            return .ignored
        case .send(let input):
            store.sendTerminalInput(input)
        case .previousHistory:
            store.historyPrevious()
        case .nextHistory:
            store.historyNext()
        case .clearComposer:
            store.clearInput()
        case .insertComposer(let text):
            store.appendInput(text)
        case .interrupt:
            store.cancel()
        }
        return .handled
    }
}

private enum SessionStatus {
    case ready
    case running
    case stopping
    case interrupted

    var label: String {
        switch self {
        case .ready: "ready"
        case .running: "running"
        case .stopping: "stopping…"
        case .interrupted: "interrupted"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .ready: "Shell ready"
        case .running: "Command running"
        case .stopping: "Interrupt requested"
        case .interrupted: "Command interrupted"
        }
    }

    var color: Color {
        switch self {
        case .ready: .green
        case .running, .stopping: .orange
        case .interrupted: .yellow
        }
    }
}

private struct RunView: View {
    let run: TerminalRun
    let textColor: Color
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(run.path) % \(run.command)")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(accent)
                .textSelection(.enabled)
                .accessibilityIdentifier("terminal.run.command")
            if !visibleTranscript.isEmpty {
                outputText
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    // One Text value gives iOS a complete selectable output
                    // block, so its edit menu can select and copy the run in
                    // one operation while preserving stderr coloring.
                    .accessibilityElement()
                    .accessibilityLabel(accessibilitySummary(for: visibleText))
                    .accessibilityHint("Terminal output")
                    .accessibilityIdentifier("terminal.run.output")
            }
            Text(run.status.label)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(run.status == .running || run.status == .stopping ? .yellow : .secondary)
                .accessibilityIdentifier("terminal.run.status")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal.run")
    }

    private var visibleTranscript: [TranscriptChunk] {
        TranscriptWindow.bounded(run.transcript, maxCharacters: 2_048)
    }

    private var visibleText: String {
        visibleTranscript.map(\.text).joined()
    }

    private var outputText: Text {
        visibleTranscript.reduce(Text("")) { text, chunk in
            text + Text(chunk.text)
                .foregroundColor(chunk.channel == .stderr ? .red.opacity(0.95) : textColor)
        }
    }

    private func accessibilitySummary(for text: String) -> String {
        // The rendered transcript is already bounded to 2,048 characters.
        // Expose that same visible text so VoiceOver and UI automation do not
        // lose a command result that follows setup or progress output.
        let limit = 2_048
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}
