import Foundation

enum RunStatus: Codable, Equatable, Sendable {
    case running
    case stopping
    case succeeded(Int32)
    case failed(Int32)
    case cancelled
    case interrupted

    var label: String {
        switch self {
        case .running: "running"
        case .stopping: "stopping…"
        case .succeeded(let code): "exit \(code)"
        case .failed(let code): "exit \(code)"
        case .cancelled: "cancelled"
        case .interrupted: "interrupted"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case code
    }

    private enum Kind: String, Codable {
        case running
        case stopping
        case succeeded
        case failed
        case cancelled
        case interrupted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .running: self = .running
        case .stopping: self = .stopping
        case .succeeded: self = .succeeded(try container.decode(Int32.self, forKey: .code))
        case .failed: self = .failed(try container.decode(Int32.self, forKey: .code))
        case .cancelled: self = .cancelled
        case .interrupted: self = .interrupted
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .running:
            try container.encode(Kind.running, forKey: .kind)
        case .stopping:
            try container.encode(Kind.stopping, forKey: .kind)
        case .succeeded(let code):
            try container.encode(Kind.succeeded, forKey: .kind)
            try container.encode(code, forKey: .code)
        case .failed(let code):
            try container.encode(Kind.failed, forKey: .kind)
            try container.encode(code, forKey: .code)
        case .cancelled:
            try container.encode(Kind.cancelled, forKey: .kind)
        case .interrupted:
            try container.encode(Kind.interrupted, forKey: .kind)
        }
    }
}

struct RunID: Codable, Hashable, Sendable {
    let rawValue: UUID

    init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

enum RuntimeEvent: Equatable, Sendable {
    case output(TranscriptChunk)
    case workingDirectory(String)
    case finished(Int32)
    case cancelled
    case interrupted
}

enum OutputChannel: Codable, Equatable, Sendable {
    case stdout
    case stderr
}

struct TranscriptChunk: Codable, Equatable, Sendable {
    let channel: OutputChannel
    let text: String
}

enum TranscriptWindow {
    static func bounded(
        _ chunks: [TranscriptChunk],
        maxCharacters: Int
    ) -> [TranscriptChunk] {
        guard maxCharacters > 0 else { return [] }

        let totalCharacters = chunks.reduce(into: 0) { total, chunk in
            total += chunk.text.count
        }
        guard totalCharacters > maxCharacters else { return chunks }

        let prefixBudget = maxCharacters / 3
        let suffixBudget = maxCharacters - prefixBudget
        let prefix = takePrefix(from: chunks, budget: prefixBudget)
        let suffix = takeSuffix(from: chunks, budget: suffixBudget)

        return prefix
            + [TranscriptChunk(
                channel: .stdout,
                text: "\n… output omitted from compact scrollback …\n"
            )]
            + suffix
    }

    private static func takePrefix(
        from chunks: [TranscriptChunk],
        budget: Int
    ) -> [TranscriptChunk] {
        var remaining = budget
        var result: [TranscriptChunk] = []
        for chunk in chunks where remaining > 0 {
            let text = String(chunk.text.prefix(remaining))
            result.append(TranscriptChunk(channel: chunk.channel, text: text))
            remaining -= text.count
        }
        return result
    }

    private static func takeSuffix(
        from chunks: [TranscriptChunk],
        budget: Int
    ) -> [TranscriptChunk] {
        var remaining = budget
        var result: [TranscriptChunk] = []
        for chunk in chunks.reversed() where remaining > 0 {
            let text = String(chunk.text.suffix(remaining))
            result.insert(TranscriptChunk(channel: chunk.channel, text: text), at: 0)
            remaining -= text.count
        }
        return result
    }
}

struct TerminalRun: Equatable, Sendable, Identifiable {
    let id: RunID
    let command: String
    let path: String
    var transcript: [TranscriptChunk] = []
    var status: RunStatus = .running

    mutating func apply(_ event: RuntimeEvent) {
        switch event {
        case .output(let chunk): transcript.append(chunk)
        case .workingDirectory: break
        case .finished(let code): status = code == 0 ? .succeeded(code) : .failed(code)
        case .cancelled: status = .cancelled
        case .interrupted: status = .interrupted
        }
    }

    mutating func requestCancellation() {
        guard status == .running else { return }
        status = .stopping
    }

    mutating func recoverAfterRelaunch() {
        switch status {
        case .running, .stopping:
            status = .interrupted
        case .succeeded, .failed, .cancelled, .interrupted:
            break
        }
    }
}

extension TerminalRun: Codable {}

struct TerminalSnapshot: Codable, Equatable, Sendable {
    var currentPath: GuestPath
    var runs: [TerminalRun]
    var shell: ShellProfile

    init(currentPath: GuestPath, runs: [TerminalRun], shell: ShellProfile = .sh) {
        self.currentPath = currentPath
        self.runs = runs
        self.shell = shell
    }

    private enum CodingKeys: String, CodingKey {
        case currentPath
        case runs
        case shell
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        currentPath = try container.decode(GuestPath.self, forKey: .currentPath)
        runs = try container.decode([TerminalRun].self, forKey: .runs)
        shell = try container.decodeIfPresent(ShellProfile.self, forKey: .shell) ?? .sh
    }

    static let empty = TerminalSnapshot(currentPath: .home, runs: [], shell: .sh)

    func recoveredAfterRelaunch() -> TerminalSnapshot {
        var recovered = self
        for index in recovered.runs.indices {
            recovered.runs[index].recoverAfterRelaunch()
        }
        return recovered
    }
}

extension OutputChannel {
    var accessibilityLabel: String {
        switch self {
        case .stdout: "standard output"
        case .stderr: "standard error"
        }
    }
}
