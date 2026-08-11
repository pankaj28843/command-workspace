import Foundation

enum TerminalSessionStorageError: LocalizedError, Equatable {
    case invalidData
    case readFailed
    case writeFailed
    case migrationFailed

    var errorDescription: String? {
        switch self {
        case .invalidData:
            "The saved session list is not readable."
        case .readFailed:
            "The saved session list could not be loaded."
        case .writeFailed:
            "The session list could not be saved atomically."
        case .migrationFailed:
            "The previous terminal session could not be copied into the session list."
        }
    }
}

struct TerminalSessionStorage {
    let root: URL
    let catalogURL: URL
    private let sessionsRoot: URL
    private let legacyJournalURL: URL

    init(root: URL, fileManager: FileManager = .default) throws {
        self.root = root
        catalogURL = root.appendingPathComponent("Sessions.json", isDirectory: false)
        sessionsRoot = root.appendingPathComponent("Sessions", isDirectory: true)
        legacyJournalURL = root.appendingPathComponent("Session.json", isDirectory: false)
        try fileManager.createDirectory(at: sessionsRoot, withIntermediateDirectories: true)
    }

    func load(fileManager: FileManager = .default) throws -> TerminalSessionCatalog? {
        guard fileManager.fileExists(atPath: catalogURL.path) else { return nil }

        let data: Data
        do {
            data = try Data(contentsOf: catalogURL)
        } catch {
            throw TerminalSessionStorageError.readFailed
        }

        do {
            return try JSONDecoder().decode(TerminalSessionCatalog.self, from: data).validated()
        } catch let error as TerminalSessionStorageError {
            throw error
        } catch {
            throw TerminalSessionStorageError.invalidData
        }
    }

    func save(_ catalog: TerminalSessionCatalog) throws {
        let data: Data
        do {
            _ = try catalog.validated()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(catalog)
        } catch {
            throw TerminalSessionStorageError.writeFailed
        }

        do {
            try data.write(to: catalogURL, options: .atomic)
        } catch {
            throw TerminalSessionStorageError.writeFailed
        }
    }

    func journal(for id: TerminalSessionID) throws -> TerminalJournal {
        try TerminalJournal(
            root: sessionsRoot.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
        )
    }

    func copyLegacyJournalIfNeeded(
        to journal: TerminalJournal,
        fileManager: FileManager = .default
    ) throws {
        guard fileManager.fileExists(atPath: legacyJournalURL.path),
              !fileManager.fileExists(atPath: journal.fileURL.path) else {
            return
        }

        do {
            try fileManager.copyItem(at: legacyJournalURL, to: journal.fileURL)
        } catch {
            throw TerminalSessionStorageError.migrationFailed
        }
    }
}
