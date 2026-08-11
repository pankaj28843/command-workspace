import Foundation

struct ShellCommandEnvelope: Equatable, Sendable {
    let command: String
    let token: String

    var marker: String {
        "__CW_DONE_\(token):"
    }

    var input: String {
        "__CW_EXEC_\(token) \(command)\n"
    }
}

enum ShellStartupHandshake {
    static let marker = "__CW_READY__"
}

struct ShellStartupParser: Sendable {
    private let marker: String
    private var buffer = ""

    init(marker: String) {
        self.marker = marker
    }

    mutating func consume(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        buffer.append(
            text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        )

        guard let markerRange = buffer.range(of: marker) else { return nil }
        guard let lineEnd = buffer[markerRange.upperBound...].firstIndex(of: "\n") else {
            return nil
        }

        let remainderStart = buffer.index(after: lineEnd)
        let remainder = String(buffer[..<markerRange.lowerBound])
            + String(buffer[remainderStart...])
        buffer.removeAll(keepingCapacity: true)
        return remainder
    }
}

enum ShellOutputEvent: Equatable, Sendable {
    case output(String)
    case finished(Int32, String)
}

struct ShellOutputParser: Sendable {
    private let marker: String
    private var buffer = ""

    init(marker: String) {
        self.marker = marker
    }

    mutating func consume(_ text: String) -> [ShellOutputEvent] {
        guard !text.isEmpty else { return [] }
        buffer.append(
            text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        )

        var events: [ShellOutputEvent] = []
        while true {
            guard let markerRange = buffer.range(of: marker) else {
                let retainedCount = longestMarkerPrefixSuffixLength()
                let emitCount = buffer.count - retainedCount
                guard emitCount > 0 else { return events }

                let split = buffer.index(buffer.startIndex, offsetBy: emitCount)
                events.append(.output(String(buffer[..<split])))
                buffer.removeSubrange(..<split)
                return events
            }

            let statusStart = markerRange.upperBound
            guard let lineEnd = buffer[statusStart...].firstIndex(of: "\n") else {
                return events
            }

            let record = String(buffer[statusStart..<lineEnd])
            let fields = record.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, let status = Int32(fields[0]) else {
                let invalidEnd = buffer.index(after: markerRange.lowerBound)
                events.append(.output(String(buffer[..<invalidEnd])))
                buffer.removeSubrange(..<invalidEnd)
                continue
            }

            let output = String(buffer[..<markerRange.lowerBound])
            if !output.isEmpty {
                events.append(.output(output))
            }
            events.append(.finished(status, String(fields[1])))

            // The interactive shell writes its next prompt after this record.
            // The next command gets a fresh parser, so do not leak that prompt
            // into the following command's transcript.
            buffer.removeAll(keepingCapacity: true)
            return events
        }
    }

    private func longestMarkerPrefixSuffixLength() -> Int {
        guard marker.count > 1 else { return 0 }
        let upperBound = min(marker.count - 1, buffer.count)
        guard upperBound > 0 else { return 0 }

        for length in stride(from: upperBound, through: 1, by: -1) {
            let suffixStart = buffer.index(buffer.endIndex, offsetBy: -length)
            if marker.hasPrefix(buffer[suffixStart...]) {
                return length
            }
        }
        return 0
    }
}

enum ShellInput {
    static let interrupt = Data([3])
    static let tab = Data([9])
    static let escape = Data([27])
    static let cursorUp = Data("\u{1b}[A".utf8)
    static let cursorDown = Data("\u{1b}[B".utf8)

    static func line(_ text: String) -> Data {
        Data("\(text)\r".utf8)
    }

    static func text(_ text: String) -> Data {
        Data(text.utf8)
    }

    static func changeDirectory(to path: GuestPath) -> Data {
        Data("cd \(quote(path.unixValue))\n".utf8)
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
