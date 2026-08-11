import Foundation

/// Converts generic terminal activity into the monotonic progress contract
/// required by iOS continued-processing tasks. Real percentages win when a
/// command emits them; unrelated output never fabricates completion.
struct CommandActivityProgress: Equatable, Sendable {
    static let totalUnitCount: Int64 = 1_000
    private static let runningCeiling: Int64 = 990

    private(set) var completedUnitCount: Int64 = 0

    mutating func observe(output: String) {
        if let percentage = Self.lastPercentage(in: output) {
            let measured = Int64((percentage * 10).rounded(.down))
            completedUnitCount = max(
                completedUnitCount,
                min(Self.runningCeiling, measured)
            )
        }
    }

    mutating func complete() {
        completedUnitCount = Self.totalUnitCount
    }

    static func title(for command: ShellCommand) -> String {
        let executable = URL(fileURLWithPath: command.executable).lastPathComponent
        let safeName = executable.isEmpty ? "command" : String(executable.prefix(40))
        return "Running \(safeName)"
    }

    private static func lastPercentage(in output: String) -> Double? {
        let assignments = output.split(whereSeparator: \.isWhitespace)
        for assignment in assignments.reversed() {
            guard assignment.hasPrefix("percent=") else { continue }
            let value = assignment.dropFirst("percent=".count)
                .prefix(while: { $0.isNumber || $0 == "." })
            if let parsed = Double(value), (0 ... 100).contains(parsed) {
                return parsed
            }
        }

        var result: Double?
        let scalars = output.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            guard scalars[index] == "%" else {
                index = scalars.index(after: index)
                continue
            }

            var start = index
            while start > scalars.startIndex {
                let previous = scalars.index(before: start)
                let scalar = scalars[previous]
                guard CharacterSet(charactersIn: "0123456789.").contains(scalar) else { break }
                start = previous
            }
            if start < index,
               let value = Double(String(String.UnicodeScalarView(scalars[start..<index]))),
               (0 ... 100).contains(value) {
                result = value
            }
            index = scalars.index(after: index)
        }
        return result
    }
}
