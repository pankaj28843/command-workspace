import Foundation
import Observation

@MainActor
@Observable
final class TerminalSession: Identifiable {
    let id: TerminalSessionID
    fileprivate(set) var title: String
    let store: TerminalStore

    init(record: TerminalSessionRecord, store: TerminalStore) {
        id = record.id
        title = record.title
        self.store = store
    }

    var record: TerminalSessionRecord {
        TerminalSessionRecord(id: id, title: title)
    }
}

@MainActor
@Observable
final class TerminalSessionRegistry {
    typealias StoreFactory = @MainActor (TerminalSessionID, TerminalJournal?) -> TerminalStore

    private(set) var sessions: [TerminalSession]
    private(set) var selectedID: TerminalSessionID
    private(set) var persistenceError: String?

    private let storage: TerminalSessionStorage?
    private let storeFactory: StoreFactory

    convenience init() {
        let location = try? WorkspaceLocation.current()
        let root = location.map {
            TerminalJournalLocation.resolve(workspaceRoot: $0.root)
        } ?? FileManager.default.temporaryDirectory.appendingPathComponent(
            "CommandWorkspacePreviewSessions",
            isDirectory: true
        )
        self.init(location: location, storageRoot: root)
    }

    init(
        location: WorkspaceLocation?,
        storageRoot: URL,
        storeFactory: StoreFactory? = nil
    ) {
        let resolvedFactory: StoreFactory = storeFactory ?? { id, journal in
            TerminalStore(
                sessionID: id,
                location: location,
                journal: journal
            )
        }
        self.storeFactory = resolvedFactory

        var resolvedStorage: TerminalSessionStorage?
        var catalog: TerminalSessionCatalog?
        var startupError: String?
        var createdInitialCatalog = false

        do {
            let candidate = try TerminalSessionStorage(root: storageRoot)
            resolvedStorage = candidate
            catalog = try candidate.load()
        } catch {
            startupError = error.localizedDescription
        }

        if catalog == nil {
            let id = TerminalSessionID()
            catalog = TerminalSessionCatalog(
                sessions: [TerminalSessionRecord(id: id, title: "Local")],
                selectedID: id
            )
            createdInitialCatalog = true
        }

        let resolvedCatalog = catalog!
        var restoredSessions: [TerminalSession] = []
        for record in resolvedCatalog.sessions {
            var journal: TerminalJournal?
            do {
                journal = try resolvedStorage?.journal(for: record.id)
                if createdInitialCatalog, let journal {
                    try resolvedStorage?.copyLegacyJournalIfNeeded(to: journal)
                }
            } catch {
                journal = nil
                startupError = error.localizedDescription
            }
            restoredSessions.append(TerminalSession(
                record: record,
                store: resolvedFactory(record.id, journal)
            ))
        }

        storage = resolvedStorage
        sessions = restoredSessions
        selectedID = resolvedCatalog.selectedID
        persistenceError = startupError

        if createdInitialCatalog {
            let recoveryNotice = persistenceError
            persistCatalog()
            if persistenceError == nil {
                persistenceError = recoveryNotice
            }
        }
    }

    var selectedSession: TerminalSession {
        session(withID: selectedID) ?? sessions[0]
    }

    func session(withID id: TerminalSessionID) -> TerminalSession? {
        sessions.first(where: { $0.id == id })
    }

    @discardableResult
    func createSession() -> TerminalSessionID {
        let id = TerminalSessionID()
        let record = TerminalSessionRecord(
            id: id,
            title: TerminalSessionName.next(in: sessions.map(\.record))
        )
        let journal: TerminalJournal?
        do {
            journal = try storage?.journal(for: id)
        } catch {
            journal = nil
            persistenceError = error.localizedDescription
        }

        sessions.append(TerminalSession(
            record: record,
            store: storeFactory(id, journal)
        ))
        selectedID = id
        persistCatalog()
        return id
    }

    func select(_ id: TerminalSessionID) {
        guard session(withID: id) != nil, selectedID != id else { return }
        selectedID = id
        persistCatalog()
    }

    @discardableResult
    func rename(_ id: TerminalSessionID, to candidate: String) -> Bool {
        guard let title = TerminalSessionName.normalized(candidate),
              let session = session(withID: id),
              session.title != title else {
            return false
        }
        session.title = title
        persistCatalog()
        return true
    }

    func canClose(_ id: TerminalSessionID) -> Bool {
        sessions.count > 1 && session(withID: id)?.store.isRunning == false
    }

    @discardableResult
    func close(_ id: TerminalSessionID) -> Bool {
        guard canClose(id), let index = sessions.firstIndex(where: { $0.id == id }) else {
            return false
        }

        let closed = sessions.remove(at: index)
        closed.store.shutdown()
        if selectedID == id {
            selectedID = sessions[min(index, sessions.count - 1)].id
        }
        persistCatalog()
        return true
    }

    func applicationDidEnterBackground() {
        sessions.forEach { $0.store.applicationDidEnterBackground() }
        persistCatalog()
    }

    func applicationDidBecomeActive() {
        sessions.forEach { $0.store.applicationDidBecomeActive() }
    }

    private func persistCatalog() {
        guard let storage else { return }
        do {
            try storage.save(TerminalSessionCatalog(
                sessions: sessions.map(\.record),
                selectedID: selectedID
            ))
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }
}
