import Foundation

enum ShellProfile: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case sh
    case bash
    case zsh

    var id: String { rawValue }

    var path: String { "/bin/\(rawValue)" }

    var displayName: String {
        switch self {
        case .sh: "POSIX sh"
        case .bash: "Bash"
        case .zsh: "Zsh"
        }
    }
}
