import Foundation

enum TerminalJournalLocation {
    static let uiTestSessionEnvironmentKey = "CW_UI_TEST_SESSION_ID"

    static func resolve(
        workspaceRoot: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        guard
            let value = environment[uiTestSessionEnvironmentKey],
            let identifier = UUID(uuidString: value)
        else {
            return workspaceRoot
        }

        return workspaceRoot
            .appendingPathComponent("UITestSessions", isDirectory: true)
            .appendingPathComponent(identifier.uuidString, isDirectory: true)
    }
}

enum TerminalJournalError: LocalizedError, Equatable {
    case invalidData
    case readFailed
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .invalidData:
            "The saved terminal session is not readable."
        case .readFailed:
            "The saved terminal session could not be read."
        case .writeFailed:
            "The terminal session could not be saved atomically."
        }
    }
}

struct TerminalJournal: Sendable {
    let fileURL: URL

    init(root: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        fileURL = root.appendingPathComponent("Session.json", isDirectory: false)
    }

    func load(fileManager: FileManager = .default) throws -> TerminalSnapshot {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return .empty
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw TerminalJournalError.readFailed
        }

        do {
            let snapshot = try JSONDecoder().decode(TerminalSnapshot.self, from: data)
            return snapshot.recoveredAfterRelaunch()
        } catch {
            throw TerminalJournalError.invalidData
        }
    }

    func save(_ snapshot: TerminalSnapshot, fileManager: FileManager = .default) throws {
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(snapshot)
        } catch {
            throw TerminalJournalError.writeFailed
        }

        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw TerminalJournalError.writeFailed
        }
    }
}
