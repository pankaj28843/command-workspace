import Foundation

enum TerminalTranscript {
    static func plainText(for runs: [TerminalRun]) -> String {
        runs.map(render).joined(separator: "\n\n")
    }

    private static func render(_ run: TerminalRun) -> String {
        var text = "\(run.path) % \(run.command)\n"
        text += run.transcript.map(\.text).joined()
        if !text.hasSuffix("\n") {
            text += "\n"
        }
        text += run.status.label
        return text
    }
}
