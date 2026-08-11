import Foundation

struct TerminalSessionID: Codable, Hashable, Sendable {
    let rawValue: UUID

    init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

struct TerminalSessionRecord: Codable, Equatable, Identifiable, Sendable {
    let id: TerminalSessionID
    var title: String
}

struct TerminalSessionCatalog: Codable, Equatable, Sendable {
    var sessions: [TerminalSessionRecord]
    var selectedID: TerminalSessionID

    func validated() throws -> TerminalSessionCatalog {
        guard !sessions.isEmpty,
              Set(sessions.map(\.id)).count == sessions.count,
              sessions.contains(where: { $0.id == selectedID }),
              sessions.allSatisfy({ TerminalSessionName.normalized($0.title) != nil }) else {
            throw TerminalSessionStorageError.invalidData
        }
        return self
    }
}

enum TerminalSessionName {
    static func normalized(_ candidate: String) -> String? {
        let words = candidate.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        return String(words.joined(separator: " ").prefix(80))
    }

    static func next(in sessions: [TerminalSessionRecord]) -> String {
        let used = Set(sessions.map(\.title))
        if !used.contains("Local") { return "Local" }

        var ordinal = 2
        while used.contains("Local \(ordinal)") {
            ordinal += 1
        }
        return "Local \(ordinal)"
    }
}
