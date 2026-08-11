import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .detail
    @State private var toolsPresented = false
    @State private var homePresented = false
    @State private var sessions = TerminalSessionRegistry()

    private var store: TerminalStore { sessions.selectedSession.store }

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                NavigationStack {
                    TerminalView(
                        session: sessions.selectedSession,
                        registry: sessions
                    ) {
                        homePresented = true
                    }
                }
                .sheet(isPresented: $homePresented) {
                    NavigationStack {
                        HomeView(store: store, sessions: sessions)
                    }
                }
            } else {
                NavigationSplitView(preferredCompactColumn: $preferredCompactColumn) {
                    HomeView(store: store, sessions: sessions, isSidebar: true)
                } detail: {
                    TerminalView(
                        session: sessions.selectedSession,
                        registry: sessions,
                        usesSidebarSessionControls: true,
                        onOpenTools: {
                        toolsPresented = true
                    })
                    .inspector(isPresented: $toolsPresented) {
                        ToolsView(store: store)
                            .inspectorColumnWidth(min: 260, ideal: 300, max: 340)
                    }
                }
            }
        }
        .tint(Color(red: 0.40, green: 0.72, blue: 1.0))
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                sessions.applicationDidEnterBackground()
            case .active:
                sessions.applicationDidBecomeActive()
            default:
                break
            }
        }
    }
}

private struct HomeView: View {
    let store: TerminalStore
    let sessions: TerminalSessionRegistry
    var isSidebar = false
    @State private var importerPresented = false
    @State private var exportPresented = false
    @State private var exportURL: URL?

    var body: some View {
        List {
            if isSidebar {
                Section {
                    ForEach(sessions.sessions) { session in
                        Button {
                            sessions.select(session.id)
                        } label: {
                            HStack(spacing: 9) {
                                Circle()
                                    .fill(session.store.isRunning ? Color.green : Color.secondary)
                                    .frame(width: 7, height: 7)
                                Text(session.title)
                                    .lineLimit(1)
                                Spacer()
                                if session.id == sessions.selectedID {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("terminal.session.\(session.id.rawValue.uuidString)")
                        .accessibilityLabel(
                            "\(session.title), \(session.store.isRunning ? "running" : "ready")"
                                + (session.id == sessions.selectedID ? ", selected" : "")
                        )
                    }
                } header: {
                    HStack {
                        Text("Sessions")
                        Spacer()
                        Button {
                            sessions.createSession()
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityIdentifier("terminal.newSession")
                        .accessibilityLabel("New session")
                        .keyboardShortcut("t", modifiers: .command)
                    }
                }
            }

            Section {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("~")
                                .font(.system(.body, design: .monospaced))
                            Text("Canonical terminal home")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.cyan)
                    }
                    Spacer()
                    Button {
                        importerPresented = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Import into Home")
                }
            }

            Section("Files") {
                if store.homeEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Home is empty")
                        Text("Shell-created files and Files imports appear here.")
                            .foregroundStyle(.secondary)
                            .font(.footnote)
                    }
                } else {
                    ForEach(store.homeEntries) { entry in
                        HStack(spacing: 10) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                .foregroundStyle(entry.isDirectory ? .cyan : .secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .font(.system(.body, design: .monospaced))
                                Text(entry.isDirectory ? "directory" : byteCountLabel(entry.byteCount))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !entry.isDirectory {
                                Button {
                                    guard let url = store.exportURL(for: entry) else { return }
                                    exportURL = url
                                    exportPresented = true
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Export \(entry.name)")
                            }
                        }
                        .accessibilityIdentifier("homeEntry.\(entry.name)")
                    }
                }
            }

            Section("Location") {
                LabeledContent("Path", value: "~")
                LabeledContent("Runtime path", value: HomePath.home.unixValue)
                if let location = store.location {
                    LabeledContent("Files location", value: "Documents/Home")
                    LabeledContent("App storage", value: location.root.lastPathComponent)
                }
            }
            if let homeError = store.homeError {
                Section("Home") {
                    Text(homeError)
                        .foregroundStyle(.orange)
                        .font(.footnote)
                }
            }
            if let persistenceError = store.persistenceError {
                Section("Session") {
                    Text(persistenceError)
                        .foregroundStyle(.orange)
                        .font(.footnote)
                }
            }
            if let persistenceError = sessions.persistenceError {
                Section("Session list") {
                    Text(persistenceError)
                        .foregroundStyle(.orange)
                        .font(.footnote)
                }
            }
            Section {
                Text("This is the same directory mounted at /home/workspace inside the guest.")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            }
        }
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(isSidebar ? .inline : .large)
        .scrollContentBackground(.hidden)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    importerPresented = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel("Import into Home")
            }
        }
        .onAppear {
            store.refreshHome()
        }
        .fileImporter(
            isPresented: $importerPresented,
            allowedContentTypes: [.item]
        ) { result in
            if case .success(let url) = result {
                store.importHomeItem(from: url)
            }
        }
        .sheet(isPresented: $exportPresented, onDismiss: {
            exportURL = nil
        }) {
            if let exportURL {
                DocumentExporter(url: exportURL)
            }
        }
    }

    private func byteCountLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct ToolsView: View {
    let store: TerminalStore

    var body: some View {
        List {
            Section("Runtime") {
                Label(store.runtime.descriptor.name, systemImage: "cpu")
                Text(store.runtime.descriptor.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Update safety") {
                Label("Versioned tool store", systemImage: "checkmark.shield")
                LabeledContent("Runtime ABI", value: store.runtime.descriptor.runtimeABI)
                LabeledContent("Active releases", value: "\(store.updateState.active.count)")
                Text("Payloads activate atomically; the previous version is retained for rollback.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Available capability") {
                CapabilityRow(name: "apk", detail: "Alpine packages", available: store.runtime.descriptor.supportsPackageManager)
                CapabilityRow(name: "pip / uvx", detail: "Generic Python package tools", available: store.runtime.descriptor.supportsPythonTools)
            }
            Section("Tool catalog") {
                ForEach(store.manifest.tools) { tool in
                    ToolRow(tool: tool)
                }
            }
        }
        .navigationTitle("Tools")
        .scrollContentBackground(.hidden)
    }
}

private struct ToolRow: View {
    let tool: ToolDefinition

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(tool.displayName)
                    .font(.system(.body, design: .monospaced))
                Text(tool.purpose)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(tool.version)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Smoke command: \(tool.smokeCommand)")
    }
}

private struct CapabilityRow: View {
    let name: String
    let detail: String
    let available: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(.body, design: .monospaced))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: available ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(available ? .green : .secondary)
                .accessibilityLabel(available ? "Available" : "Planned")
        }
    }
}
