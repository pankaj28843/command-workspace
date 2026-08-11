import Foundation

struct ShellCommand: Equatable, Sendable {
    let rawValue: String
    let arguments: [String]

    var executable: String { arguments[0] }

    init(_ rawValue: String) throws {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ShellCommandError.empty }

        var arguments: [String] = []
        var token = ""
        var quote: Character?
        var escaped = false

        for character in trimmed {
            if escaped {
                token.append(character)
                escaped = false
                continue
            }

            if character == "\\" {
                escaped = true
                continue
            }

            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    token.append(character)
                }
                continue
            }

            if character == "'" || character == "\"" {
                quote = character
            } else if character.isWhitespace {
                if !token.isEmpty {
                    arguments.append(token)
                    token = ""
                }
            } else {
                token.append(character)
            }
        }

        if escaped { token.append("\\") }
        guard quote == nil else { throw ShellCommandError.unterminatedQuote }
        if !token.isEmpty { arguments.append(token) }
        guard !arguments.isEmpty else { throw ShellCommandError.empty }

        self.rawValue = trimmed
        self.arguments = arguments
    }
}

enum ShellCommandError: Error, Equatable {
    case empty
    case unterminatedQuote
}
